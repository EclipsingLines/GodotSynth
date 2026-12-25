extends SceneTree
# MIDI export: the writer's bytes, the tempo map and note times of rendered cues, channels, drum
# keys, velocities and "cue_render --midi". The file is read back by the reader below, which shares
# no code with the writer.
# Run: Godot --headless --path project -s ../tests/test_midi_file.gd

const MidiFile = preload("res://addons/godot_synth/midi/synth_midi_file.gd")
const Export = preload("res://addons/godot_synth/cue/cue_midi_export.gd")
const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")

const RATE := 44100.0
const DIR := "user://test_midi_file"

const PLAIN := """tempo 120
state a:
  s("kick*4")
  note("40 43").s("bass").legato(0.5)
  s("hat*8").gain(0.5)
  s("marker*4")
"""

const STEP := """tempo 120
transition a -> b on bar
transition b -> a on bar
state a:
  s("kick*4")
  note("40*3").s("bass").legato(0.5)
state b tempo 93:
  s("hat*8")
"""

const GLIDE := """tempo 120
transition a -> b on bar tempo 3
transition b -> a on bar tempo 1
state a:
  s("kick*16")
state b tempo 67:
  s("hat*16")
"""

const BOUND := """tempo 100 3/4
param danger 0..1 = 0
bind tempo <- danger 90..180
state a:
  s("kick*6")
"""

const LAYERS := """tempo 120
param danger 0..1 = 0
state a:
  s("kick")
  layer high when danger > 0.5:
    note("72*4").s("lead").legato(0.5)
"""

var failures: Array[String] = []
var catalog: CueCatalog


func check(name: String, ok: bool, detail: String = "") -> void:
	if ok:
		print("PASS " + name)
	else:
		print("FAIL " + name + ": " + detail)
		failures.append(name)


func _initialize() -> void:
	catalog = CueCatalog.load_project()
	DirAccess.make_dir_recursive_absolute(DIR)
	test_writer()
	test_plain()
	test_tempo("tempo per state", STEP, [{"at": 1.5, "set_state": "b"}, {"at": 3.5, "set_state": "a"}], 6.0)
	test_tempo("glide", GLIDE, [{"at": 0.5, "set_state": "b"}, {"at": 5.5, "set_state": "a"}], 8.0)
	test_tempo("bound tempo", BOUND, [{"at": 1.1, "set_param": "danger", "value": 1.0},
			{"at": 3.3, "set_param": "danger", "value": 0.3}], 6.0)
	test_constant_meter()
	test_long_course()
	test_layers()
	test_mapping()
	test_many_instruments()
	test_cli()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)


# ------------------------------------------------------------------ reader

func u16(b: PackedByteArray, at: int) -> int:
	return (b[at] << 8) | b[at + 1]


func u32(b: PackedByteArray, at: int) -> int:
	return (u16(b, at) << 16) | u16(b, at + 2)


# [value, position after it]
func vlq(b: PackedByteArray, at: int) -> Array:
	var value := 0
	for i in 4:
		var byte := b[at + i]
		value = value * 128 + (byte & 0x7F)
		if byte < 128:
			return [value, at + i + 1]
	return [-1, b.size()]


# {ok, error, format, division, tracks: Array of Array of {tick, status, meta, data}}
func read(b: PackedByteArray) -> Dictionary:
	var bad := {"ok": false, "error": "header", "tracks": [], "format": -1, "division": 0}
	if b.size() < 14 or b.slice(0, 4).get_string_from_ascii() != "MThd" or u32(b, 4) != 6:
		return bad
	var file := {"ok": true, "error": "", "format": u16(b, 8), "division": u16(b, 12), "tracks": []}
	var at := 14
	for t in u16(b, 10):
		if at + 8 > b.size() or b.slice(at, at + 4).get_string_from_ascii() != "MTrk":
			bad.error = "track header %d" % t
			return bad
		var end := at + 8 + u32(b, at + 4)
		if end > b.size():
			bad.error = "track length %d" % t
			return bad
		at += 8
		var tick := 0
		var events: Array = []
		while at < end:
			var delta := vlq(b, at)
			tick += delta[0]
			at = delta[1]
			var status := b[at]
			at += 1
			if status == 0xFF:
				var type := b[at]
				var length := vlq(b, at + 1)
				events.append({"tick": tick, "status": status, "meta": type,
						"data": b.slice(length[1], length[1] + length[0])})
				at = length[1] + length[0]
			elif status & 0xF0 == 0x80 or status & 0xF0 == 0x90:
				events.append({"tick": tick, "status": status, "meta": -1, "data": b.slice(at, at + 2)})
				at += 2
			else:
				bad.error = "status %d" % status
				return bad
		if at != end or events.is_empty() or events.back().meta != 0x2F or not events.back().data.is_empty() \
				or events.filter(func(e: Dictionary) -> bool: return e.meta == 0x2F).size() != 1:
			bad.error = "end of track %d" % t
			return bad
		file.tracks.append(events)
	if at != b.size():
		bad.error = "trailing bytes"
		return bad
	return file


# The second of a tick by the file's own tempo events.
func seconds(file: Dictionary, tick: int) -> float:
	var sec := 0.0
	var from := 0
	var usec := 500000
	for e: Dictionary in file.tracks[0]:
		if e.meta != 0x51:
			continue
		if e.tick > tick:
			break
		sec += float(e.tick - from) / file.division * usec * 1.0e-6
		from = e.tick
		usec = (e.data[0] << 16) | (e.data[1] << 8) | e.data[2]
	return sec + float(tick - from) / file.division * usec * 1.0e-6


func text_of(events: Array, meta: int) -> Array:
	return events.filter(func(e: Dictionary) -> bool: return e.meta == meta).map(
			func(e: Dictionary) -> String: return e.data.get_string_from_utf8())


func track_names(file: Dictionary) -> Array:
	return file.tracks.map(func(t: Array) -> String: return text_of(t, 3)[0] if not text_of(t, 3).is_empty() else "")


# The notes of a track: {on, off, channel, key, velocity} in ticks, by start. Also fails on a note
# that starts while the same one sounds, or never ends.
func notes_of(file: Dictionary, index: int) -> Array:
	var out: Array = []
	var open := {}
	for e: Dictionary in file.tracks[index]:
		if e.meta >= 0:
			continue
		var id: int = (e.status & 0x0F) * 128 + e.data[0]
		if e.status & 0xF0 == 0x90 and e.data[1] > 0:
			if open.has(id):
				check("no note starts while it sounds", false, "track %d tick %d" % [index, e.tick])
			open[id] = {"on": e.tick, "off": -1, "channel": e.status & 0x0F, "key": e.data[0], "velocity": e.data[1]}
			out.append(open[id])
		elif open.has(id):
			open[id].off = e.tick
			open.erase(id)
		else:
			check("no end without a note", false, "track %d tick %d" % [index, e.tick])
	if not open.is_empty():
		check("every note ends", false, "track %d" % index)
	return out


func track(file: Dictionary, name: String) -> Array:
	var index := track_names(file).find(name)
	return notes_of(file, index) if index > 0 else []


# ------------------------------------------------------------------ tests

func render(source: String, events: Array = [], cycles := 2.0, with: CueCatalog = null) -> Dictionary:
	var scenario := {"duration_cycles": cycles, "tail_sec": 0.0, "events": events}
	var result := RendererScript.render(source, scenario, catalog if with == null else with)
	if not result.ok:
		check("render", false, str(result.diagnostics))
		finish_now()
	return result


func finish_now() -> void:
	print("FAILED: " + ", ".join(failures))
	quit(1)


func export_of(result: Dictionary, with: CueCatalog = null) -> Dictionary:
	var built := Export.build(result, catalog if with == null else with, "song")
	var file := read(built.file.to_bytes())
	check("the file parses", file.ok, file.error)
	if not file.ok:
		finish_now()
	file.built = built
	return file


func test_writer() -> void:
	var expected := {0: [0], 127: [0x7F], 128: [0x81, 0x00], 16383: [0xFF, 0x7F], 16384: [0x81, 0x80, 0x00],
			2097151: [0xFF, 0xFF, 0x7F], 2097152: [0x81, 0x80, 0x80, 0x00]}
	for value: int in expected:
		var got := MidiFile.variable_length(value)
		check("variable length %d" % value, got == PackedByteArray(expected[value]), str(got))

	var midi := MidiFile.new()
	midi.ticks_per_quarter = 480
	midi.title = "T"
	midi.add_tempo(0, 500000)
	var t := midi.add_track("x")
	midi.add_note(t, 2, 60, 100, 0, 128)
	midi.add_note(t, 2, 61, 100, 16384, 16384) # no length
	var bytes := midi.to_bytes()
	var want := PackedByteArray([0x4D, 0x54, 0x68, 0x64, 0, 0, 0, 6, 0, 1, 0, 2, 1, 0xE0])
	check("header: format 1, two tracks, 480, big-endian", bytes.slice(0, 14) == want, str(bytes.slice(0, 14)))
	var second := PackedByteArray([
			0x4D, 0x54, 0x72, 0x6B, 0, 0, 0, 27,
			0, 0xFF, 3, 1, 0x78,
			0, 0x92, 60, 100,
			0x81, 0x00, 0x82, 60, 64,
			0x81, 0x7F, 0x00, 0x92, 61, 100])
	check("track bytes, delta times of two bytes", bytes.slice(bytes.size() - 35, bytes.size() - 35 + 22) == second.slice(0, 22),
			str(bytes.slice(bytes.size() - 35)))
	var file := read(bytes)
	check("reads back", file.ok, file.error)
	var notes := notes_of(file, 1) if file.ok else []
	check("a note of no length lasts a tick", notes.size() == 2 and notes[1].on == 16384 and notes[1].off == 16385, str(notes))

	midi = MidiFile.new()
	var a := midi.add_track("a")
	var b := midi.add_track("b")
	midi.add_note(a, 0, 60, 90, 0, 1000)
	midi.add_note(a, 0, 60, 80, 500, 700)   # inside the first
	midi.add_note(a, 0, 62, 80, 0, 100)     # back to back
	midi.add_note(a, 0, 62, 80, 100, 200)
	midi.add_note(a, 0, 64, 50, 0, 100)     # the same start twice
	midi.add_note(a, 0, 64, 70, 0, 300)
	midi.add_note(a, 9, 36, 70, 0, 960)     # over tracks
	midi.add_note(b, 9, 36, 70, 480, 960)
	file = read(midi.to_bytes())
	var spans := {}
	for i in [1, 2]:
		for n: Dictionary in notes_of(file, i):
			(spans.get_or_add("%d/%d/%d" % [i, n.channel, n.key], []) as Array).append([n.on, n.off, n.velocity])
	check("overlap: the earlier note ends at the next", spans.get("1/0/60") == [[0, 500, 90], [500, 700, 80]], str(spans))
	check("back to back: off before on", spans.get("1/0/62") == [[0, 100, 80], [100, 200, 80]], str(spans))
	check("two notes on one tick become one", spans.get("1/0/64") == [[0, 300, 70]], str(spans))
	check("overlap over two tracks leaves a tick", spans.get("1/9/36") == [[0, 479, 70]] and spans.get("2/9/36") == [[480, 960, 70]], str(spans))
	check("save to a missing folder fails", midi.save("user://no/such/folder/x.mid") != OK)


# Every note of the render, per instrument: its start and end in the file's seconds against the frames.
func check_times(name: String, result: Dictionary, file: Dictionary, limit: float) -> void:
	var expected := {}
	for e: Dictionary in result.events:
		if e.type == "note":
			(expected.get_or_add(String(e.track).get_slice("/", 1), []) as Array).append(e)
	var worst := 0.0
	var count := 0
	var complete := true
	for instrument: String in expected:
		var wanted: Array = expected[instrument]
		wanted.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.on_frame < b.on_frame)
		var got := track(file, instrument)
		complete = complete and got.size() == wanted.size()
		for i in mini(got.size(), wanted.size()):
			worst = maxf(worst, absf(seconds(file, got[i].on) - wanted[i].on_frame / RATE))
			worst = maxf(worst, absf(seconds(file, got[i].off) - wanted[i].off_frame / RATE))
			count += 1
	check(name + ": every note is there", complete and count > 0, "%d notes" % count)
	check(name + ": note times within %.2f ms" % (limit * 1000.0), worst <= limit, "%.3f ms" % (worst * 1000.0))


func test_plain() -> void:
	var result := render(PLAIN)
	var file := export_of(result)
	check("format 1, 960 ticks", file.format == 1 and file.division == 960)
	var names := track_names(file)
	check("one track per instrument, no marker instrument", names == ["song", "bass", "hat", "kick"], str(names))
	var tempos: Array = file.tracks[0].filter(func(e: Dictionary) -> bool: return e.meta == 0x51)
	check("one tempo, 120 BPM", tempos.size() == 1 and tempos[0].data == PackedByteArray([0x07, 0xA1, 0x20]), str(tempos))
	var meter: Array = file.tracks[0].filter(func(e: Dictionary) -> bool: return e.meta == 0x58)
	check("time signature 4/4", meter.size() == 1 and meter[0].data == PackedByteArray([4, 2, 24, 8]), str(meter))
	check("the state is a marker", text_of(file.tracks[0], 6) == ["a"], str(text_of(file.tracks[0], 6)))
	check("the first track lasts the render", file.tracks[0].back().tick == 2 * 4 * 960, str(file.tracks[0].back()))
	# Constant tempo: within a tick.
	check_times("constant tempo", result, file, 0.5 / 960.0)
	var kick := track(file, "kick")
	check("kick: channel 10, key 36, on the beats", kick.map(func(n: Dictionary) -> Array: return [n.on, n.channel, n.key])
			== range(8).map(func(i: int) -> Array: return [i * 960, 9, 36]), str(kick))
	var hat := track(file, "hat")
	check("hat: key 42, gain halves the velocity", hat.size() == 16 and hat[0].key == 42 and hat[0].velocity == 51 and kick[0].velocity == 102,
			"%s %s" % [hat.slice(0, 1), kick.slice(0, 1)])
	var bass := track(file, "bass")
	check("bass: channel 1, its notes, half as long", bass.size() == 4 and bass[0].channel == 0 and bass[0].key == 40 and bass[1].key == 43
			and bass[0].off - bass[0].on == 960, str(bass))
	check("note count", file.built.notes == 8 + 16 + 4 and file.built.skipped == 0, str(file.built))

	var empty := render("tempo 100\nstate a:\n  s(\"kick\").gain(0)\n")
	var nothing := export_of(empty)
	check("a cue without notes: the first track alone", nothing.tracks.size() == 1 and nothing.built.notes == 0)


func test_tempo(name: String, source: String, events: Array, cycles: float) -> void:
	var result := render(source, events, cycles)
	var file := export_of(result)
	var tempos: Array = file.tracks[0].filter(func(e: Dictionary) -> bool: return e.meta == 0x51)
	var distinct := {}
	for e: Dictionary in tempos:
		distinct[e.data] = true
	check(name + ": the tempo changes", distinct.size() >= (2 if name == "tempo per state" else 5), str(distinct.size()))
	check_times(name, result, file, 0.002)
	if name == "tempo per state":
		var bpm: Array = tempos.map(func(e: Dictionary) -> float:
			return snappedf(60.0e6 / ((e.data[0] << 16) | (e.data[1] << 8) | e.data[2]), 0.01))
		check("the state tempos are the file's", bpm == [120.0, 93.0, 120.0], str(bpm))
		check("a marker at each switch", text_of(file.tracks[0], 6) == ["a", "b", "a"], str(text_of(file.tracks[0], 6)))
		var marks: Array = file.tracks[0].filter(func(e: Dictionary) -> bool: return e.meta == 6).map(
				func(e: Dictionary) -> int: return e.tick)
		check("markers on the bar lines", marks == [0, 2 * 3840, 4 * 3840], str(marks))
	if name == "bound tempo":
		var meter: Array = file.tracks[0].filter(func(e: Dictionary) -> bool: return e.meta == 0x58)
		check("time signature 3/4", meter.size() == 1 and meter[0].data[0] == 3, str(meter))
		check("a bar of 3/4 is three quarters", track(file, "kick")[6].on == 2880, str(track(file, "kick")[6]))


# One tempo and a bar that is not of four beats.
func test_constant_meter() -> void:
	var result := render("tempo 90 3/4\nstate a:\n  s(\"kick*3\")\n")
	var file := export_of(result)
	var tempos: Array = file.tracks[0].filter(func(e: Dictionary) -> bool: return e.meta == 0x51)
	check("3/4 at 90: one tempo of 90 BPM", tempos.size() == 1 and tempos[0].data == PackedByteArray([0x0A, 0x2C, 0x2B]), str(tempos))
	check_times("3/4 at 90", result, file, 0.5 / 960.0)


# A tempo map as a long glide makes it, of steps that each round to whole frames the same way:
# at the tempos as they are, the file would end up milliseconds off.
func test_long_course() -> void:
	var transport := SynthTransport.new()
	transport.sample_rate = int(RATE)
	transport.reset_tempo(1.0)
	for i in 256:
		transport.set_cps_at(i / 16.0, RATE / (16.0 * (2756.49 if i % 2 == 0 else 2756.45)))
	var result := render("state a:\n  s(\"kick\")\n")
	result.tempo_map = transport.get_segments()
	result.duration_cycles = 16.0
	var events: Array[Dictionary] = []
	for i in 16:
		var on := transport.cycle_to_frame(i)
		events.append({"type": "note", "track": "a/kick", "note": 36.0, "velocity": 1.0, "on_frame": on,
				"off_frame": on + 1000, "controls": {}})
	result.events = events
	transport.free()
	var file := export_of(result)
	check_times("256 steps of tempo", result, file, 0.0005)
	# The notes are on the cue's bars in the file too, which the times alone do not show.
	var off_grid: Array = track(file, "kick").map(func(n: Dictionary) -> int: return n.on - (n.on + 1920) / 3840 * 3840)
	check("256 steps of tempo: notes on the bar lines", off_grid.size() == 16 and off_grid.all(
			func(d: int) -> bool: return absi(d) <= 1), str(off_grid))


func test_layers() -> void:
	var off := render(LAYERS)
	check("the render has muted notes", off.events.any(func(e: Dictionary) -> bool: return e.type == "muted_note"))
	check("a layer that is off is left out", track_names(export_of(off)) == ["song", "kick"])
	var on := render(LAYERS, [{"at": 1.0, "set_param": "danger", "value": 1.0}], 3.0)
	var lead := track(export_of(on), "lead")
	check("and there from when it is on", lead.size() == 8 and lead[0].on == 3840, str(lead))


# Events made by hand: what a cue can hardly be made to play.
func test_mapping() -> void:
	var result := render("state a:\n  s(\"kick\")\n")
	var events: Array[Dictionary] = []
	for spec: Array in [["kick", 60.0, 1.0, 0], ["snare", 48.0, 0.001, 0], ["hat", 84.0, 0.5, 0], ["lead", -1.0, 0.5, 0],
			["lead", 128.0, 0.5, 100], ["lead", 127.0, 0.5, 200], ["lead", 59.6, 0.5, 300], ["pad", 60.0, 0.0, 0]]:
		events.append({"type": "note", "track": "a/" + spec[0], "note": spec[1], "velocity": spec[2],
				"on_frame": spec[3] * 100, "off_frame": spec[3] * 100 + 50, "controls": {}})
	result.events = events
	var file := export_of(result)
	check("notes outside 0 to 127 are counted and left out", file.built.skipped == 2 and track(file, "lead").map(
			func(n: Dictionary) -> int: return n.key) == [127, 60], str(file.built))
	check("velocity 1 to 127", track(file, "kick")[0].velocity == 127 and track(file, "snare")[0].velocity == 1)
	check("a silent note is not written", not "pad" in track_names(file))
	check("drum keys", [track(file, "kick")[0].key, track(file, "snare")[0].key, track(file, "hat")[0].key] == [36, 38, 42])
	var keys := {"kick2": 36, "bd": 36, "Snare_soft": 38, "sd": 38, "open_hat": 46, "openhat": 46, "oh": 46, "hh": 42,
			"closed_hat": 42, "clap": 39, "rim": 37, "low_tom": 45, "crash": 49, "ride": 51, "cowbell": 56}
	for instrument: String in keys:
		var got := Export.drum_key(instrument, 60)
		check("drum key of " + instrument, got == keys[instrument], str(got))
	check("an unknown drum keeps a percussion note", Export.drum_key("shaker", 70) == 70 and Export.drum_key("bottom", 100) == 37)


func test_many_instruments() -> void:
	var instruments := {}
	var source := "state a:\n"
	for i in 18:
		var name := "v%02d" % i
		instruments[name] = {"preset": "BassPreset", "polyphony": 1}
		source += "  note(\"%d\").s(\"%s\")\n" % [40 + i, name]
	var many := CueCatalog.from_dict({"version": 1, "instruments": instruments})
	var file := export_of(render(source, [], 1.0, many), many)
	var channels: Array = range(1, file.tracks.size()).map(func(i: int) -> int:
		var found := notes_of(file, i)
		return found[0].channel if not found.is_empty() else -1)
	check("18 instruments: 15 channels without the tenth, then over again",
			channels == [0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 11, 12, 13, 14, 15, 0, 1, 2], str(channels))


func test_cli() -> void:
	var cue := DIR.path_join("song.cue")
	var mid := DIR.path_join("song.mid")
	var wav := DIR.path_join("song.wav")
	var writer := FileAccess.open(cue, FileAccess.WRITE)
	writer.store_string(PLAIN)
	writer.close()
	for path: String in [mid, wav]:
		DirAccess.remove_absolute(path)
	var only: Dictionary = RendererScript.run(PackedStringArray([cue, "--midi", mid]))
	var line: Variant = JSON.parse_string(only.lines[0]) if only.lines.size() == 1 else null
	check("--midi without --out", only.exit_code == 0 and line is Dictionary and line.get("ok") == true, str(only))
	check("the JSON line names the file and the notes, and no wav", line is Dictionary and line.get("midi") == mid
			and int(line.get("midi_notes", 0)) == 8 * 14 and not line.has("out") and not line.has("midi_skipped"), str(only))
	var file := read(FileAccess.get_file_as_bytes(mid))
	check("the written file parses and is named after the cue", file.ok and track_names(file)[0] == "song", file.error)
	check("no wav was written", not FileAccess.file_exists(wav))
	DirAccess.remove_absolute(mid)
	var both: Dictionary = RendererScript.run(PackedStringArray([cue, "--out", wav, "--midi", mid]))
	check("--midi with --out", both.exit_code == 0 and FileAccess.file_exists(wav) and FileAccess.file_exists(mid)
			and both.lines.size() == 1 and JSON.parse_string(both.lines[0]).out == wav, str(both))
	var unwritable: Dictionary = RendererScript.run(PackedStringArray([cue, "--midi", "user://no/such/folder/x.mid"]))
	check("an unwritable --midi path exits 2 with an error", unwritable.exit_code == 2 and unwritable.error.contains("x.mid")
			and unwritable.lines.is_empty(), str(unwritable))
	check("--midi needs a value", RendererScript.run(PackedStringArray([cue, "--midi"])).exit_code == 2)
