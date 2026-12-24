extends SceneTree
# Times in beats: LFO.sync and delay_beats, the tempo of a player, an offline mixer and a cue,
# measured on rendered audio.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_tempo_sync.gd

const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")

const SR := 44100
const DIR := "res://_tmp_tempo_sync"

var failures: Array[String] = []

func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ": " + detail)
	if not ok:
		failures.append(name)

func finish() -> void:
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)

# --- sounds -------------------------------------------------------------------------------------

func param(base: float, source: ModulationSource = null, amount := 0.0) -> ModulatedParameter:
	var p := ModulatedParameter.new()
	p.mod_min = -100.0
	p.mod_max = 100.0
	p.base_value = base
	p.source = source
	p.mod_amount = amount
	return p

func adsr(attack: float, decay: float, sustain: float, release := 0.005) -> ADSR:
	var a := ADSR.new()
	a.attack = attack
	a.decay = decay
	a.sustain_level = sustain
	a.release = release
	return a

func lfo(sync: int, beats: float, wave := 0) -> LFO:
	var l := LFO.new()
	l.sync = sync as LFO.Sync
	l.beats = beats
	l.set("wave_type", wave)
	return l

# A sine; amp is its amplitude parameter, held at full level without one.
func sine(effects: Array = [], amp: ModulatedParameter = null) -> VASynthConfiguration:
	var sound := VASynthConfiguration.new()
	sound.waveform_modulation = param(0.0)
	sound.amplitude_modulation = amp if amp else param(0.0, adsr(0.002, 0.01, 1.0), 0.5)
	sound.pitch_modulation = param(0.0)
	sound.pulse_width_modulation = param(0.5)
	sound.top_waveform = 0
	sound.middle_waveform = 0
	sound.bottom_waveform = 0
	if not effects.is_empty():
		sound.effect_chain = chain(effects)
	return sound

func click(effects: Array) -> VASynthConfiguration:
	return sine(effects, param(0.0, adsr(0.0005, 0.004, 0.0), 0.8))

func chain(effects: Array) -> EffectChain:
	var c := EffectChain.new()
	for effect: SynthAudioEffect in effects:
		c.add_effect(effect)
	return c

func echo(beats: float, feedback := 0.0, kind := "DelayEffect") -> SynthAudioEffect:
	var e: SynthAudioEffect = ClassDB.instantiate(kind)
	e.set("delay_beats", beats)
	e.get_parameter("feedback").base_value = feedback
	e.get_parameter("mix").base_value = 0.5
	if kind == "TapeDelay":
		for name: String in ["wow_amount", "saturation", "filtering"]:
			e.get_parameter(name).base_value = 0.0
	if kind == "PingPongDelay":
		e.get_parameter("offset").base_value = 0.0
		e.get_parameter("cross_feedback").base_value = 1.0
	return e

# --- rendering ----------------------------------------------------------------------------------

# notes: [on, off] frames. tempi: [bpm, frame, beat]. Renders in blocks of `block`.
func render(sound: SynthConfiguration, notes: Array, tempi: Array, frames: int, block := 4096,
		note := 69.0) -> PackedVector2Array:
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	var track := mixer.add_track(sound, 4)
	for t: Array in tempi:
		mixer.schedule_tempo(t[0], t[1], t[2])
	for n: Array in notes:
		mixer.schedule_note(track, note, 1.0, n[0], n[1])
	var out := PackedVector2Array()
	while out.size() < frames:
		out.append_array(mixer.render(mini(block, frames - out.size())))
	return out

func first_over(a: PackedVector2Array, from: int, level: float) -> int:
	for i in range(from, a.size()):
		if absf(a[i].x) > level:
			return i
	return -1

func peak(a: PackedVector2Array, from: int, to: int) -> float:
	var p := 0.0
	for i in range(maxi(from, 0), mini(to, a.size())):
		p = maxf(p, maxf(absf(a[i].x), absf(a[i].y)))
	return p

func largest_step(a: PackedVector2Array, from: int, to: int) -> float:
	var p := 0.0
	for i in range(from, mini(to, a.size())):
		p = maxf(p, absf(a[i].x - a[i - 1].x))
	return p

func largest_difference(a: PackedVector2Array, b: PackedVector2Array, offset := 0) -> float:
	var p := 0.0
	for i in mini(a.size() - offset, b.size()):
		p = maxf(p, maxf(absf(a[i + offset].x - b[i].x), absf(a[i + offset].y - b[i].y)))
	return p

# Frames from a dry click at `at` to its first echo: the echo is what the click without an effect
# does not explain.
func echo_delay(out: PackedVector2Array, dry: PackedVector2Array, at: int) -> int:
	var first := first_over(dry, at, 0.001)
	for i in range(first, out.size()):
		var expected := 0.5 * dry[i].x if i < dry.size() else 0.0
		if absf(out[i].x - expected) > 0.0005:
			return i - first
	return -1

# The frames where a square tremolo changes between loud and quiet.
func edges(a: PackedVector2Array, from: int, to: int) -> PackedInt32Array:
	var out := PackedInt32Array()
	var loud := peak(a, from, from + 60) > 0.4
	var i := from + 1
	while i < to:
		var now := peak(a, i, i + 60) > 0.4
		if now != loud:
			# The window's far end has just reached the louder part, or its start left it.
			out.append(i + 59 if now else i)
			loud = now
			i += 200
		else:
			i += 1
	return out

func near(found: PackedInt32Array, wanted: Array, tolerance := 80) -> bool:
	if found.size() != wanted.size():
		return false
	for i in found.size():
		if absi(found[i] - int(wanted[i])) > tolerance:
			return false
	return true

# --- checks -------------------------------------------------------------------------------------

func test_echo_times() -> void:
	var dry := render(click([]), [[1000, 1200]], [], SR)
	for kind: String in ["DelayEffect", "TapeDelay", "PingPongDelay"]:
		for case: Array in [[120.0, 0.5], [90.0, 0.75], [174.0, 1.0], [61.3, 0.25]]:
			var tempi: Array = [] if case[0] == 120.0 else [[case[0], 0, 0.0]]
			var out := render(click([echo(case[1], 0.0, kind)]), [[1000, 1200]], tempi, 3 * SR)
			var wanted := roundi(case[1] * 60.0 / case[0] * SR)
			var found := echo_delay(out, dry, 1000)
			# The tape's filters move the onset by a few samples.
			var tolerance := 6 if kind == "TapeDelay" else 1
			check("%s %s beats at %s BPM" % [kind, case[1], case[0]], absi(found - wanted) <= tolerance,
					"%d, wanted %d" % [found, wanted])

func test_limits() -> void:
	var dry := render(click([]), [[1000, 1200]], [], SR)
	# 8 beats at 60 BPM are 8 s: halved once. 64 beats at 30 BPM are 128 s: halved five times.
	for case: Array in [[60.0, 8.0, 4.0], [30.0, 64.0, 4.0], [20.0, 1.5, 2.25]]:
		var out := render(click([echo(case[1])]), [[1000, 1200]], [[case[0], 0, 0.0]], 6 * SR)
		var found := echo_delay(out, dry, 1000)
		check("echo of %s beats at %s BPM is %s s" % [case[1], case[0], case[2]],
				absi(found - roundi(case[2] * SR)) <= 1, str(found))
	# The tail and the gap that end voices follow the tempo: a slow echo is not cut off.
	var slow := render(click([echo(2.0, 0.5)]), [[0, 200]], [[40.0, 0, 0.0]], 10 * SR)
	for n in [1, 2, 3]:
		check("echo %d of a slow delay is heard" % n, peak(slow, n * 3 * SR - 100, n * 3 * SR + 400) > 0.02,
				str(peak(slow, n * 3 * SR - 100, n * 3 * SR + 400)))
	var master := click([])
	master.master_effect_chain = chain([echo(2.0, 0.5)])
	var tail := render(master, [[0, 200]], [[40.0, 0, 0.0]], 13 * SR)
	check("master echo of a slow delay is heard", peak(tail, 3 * SR - 100, 3 * SR + 400) > 0.05
			and peak(tail, 6 * SR - 100, 6 * SR + 400) > 0.02, str(peak(tail, 6 * SR - 100, 6 * SR + 400)))

	# Past the tail as it was at 120 BPM.
	check("the master tail is measured again after a tempo change", peak(tail, 12 * SR - 100, 12 * SR + 400) > 0.01,
			str(peak(tail, 12 * SR - 100, 12 * SR + 400)))
	# The master chain's right channel is a copy of the effect: it has the tempo too.
	var apart := 0.0
	for frame: Vector2 in tail:
		apart = maxf(apart, absf(frame.x - frame.y))
	check("the right channel echoes at the same time", apart < 1e-6, str(apart))

func test_modulated_delay_time() -> void:
	var dry := render(click([]), [[1000, 1200]], [], 3 * SR)
	for kind: String in ["DelayEffect", "TapeDelay", "PingPongDelay"]:
		var e := echo(0.5, 0.0, kind)
		var p: ModulatedParameter = e.get_parameter("delay_time")
		p.source = lfo(LFO.SYNC_OFF, 1.0, 1) # A square of slow rate: +1 for the whole click
		p.mod_amount = 0.01
		var found := echo_delay(render(click([e]), [[1000, 1200]], [], SR), dry, 1000)
		check("modulation of delay_time adds to the synced time: " + kind,
				absi(found - roundi(0.26 * SR)) <= 6, str(found))
	# A voice waits for an echo that modulation has made long.
	var long := echo(0.5)
	var time: ModulatedParameter = long.get_parameter("delay_time")
	var slow := lfo(LFO.SYNC_OFF, 1.0, 1)
	slow.rate = 0.01
	time.source = slow
	time.mod_amount = 1.5
	var out := render(click([long]), [[1000, 1200]], [], 3 * SR)
	var late := echo_delay(out, dry, 1000)
	check("the voice waits for a modulated echo", absi(late - roundi(1.75 * SR)) <= 6, str(late))

func tremolo(sync: int, beats: float) -> VASynthConfiguration:
	return sine([], param(0.5, lfo(sync, beats, 1), 0.4))

func grid(from: int, to: int, origin: float, step: float) -> Array:
	var out: Array = []
	var k := ceili((from - origin) / step)
	while origin + k * step < to:
		out.append(roundi(origin + k * step))
		k += 1
	return out

func test_tremolo_phase() -> void:
	var half := 0.25 * 60.0 / 120.0 * SR # half a turn of half a beat
	for on: int in [3000, 7100]:
		var song := render(tremolo(LFO.SYNC_SONG, 0.5), [[on, SR]], [], SR, 4096, 93.0)
		var found := edges(song, on + 200, SR - 200)
		check("SYNC_SONG: the note from %d keeps the music's grid" % on, near(found, grid(on + 200, SR - 200, 0.0, half)),
				str(found))
		var own := render(tremolo(LFO.SYNC_NOTE, 0.5), [[on, SR]], [], SR, 4096, 93.0)
		found = edges(own, on + 200, SR - 200)
		check("SYNC_NOTE: the note from %d counts from its start" % on, near(found, grid(on + 200, SR - 200, on, half)),
				str(found))
	# Offline renders of one note take the tempo too.
	var note := SynthOfflineRenderer.render_note_stereo(tremolo(LFO.SYNC_NOTE, 0.5), 93.0, 1.0, 1.0, -1.0, SR, 512, 90.0)
	var found := edges(note, 200, SR - 200)
	check("SynthOfflineRenderer takes a tempo", near(found, grid(200, SR - 200, 0.0, 0.25 * 60.0 / 90.0 * SR)), str(found))

func test_tempo_change() -> void:
	# At frame 30000 the tempo goes from 120 to 90, the position going on.
	var at := 30000
	var beat_at := float(at) / SR * 2.0
	var tempi: Array = [[90.0, at, beat_at]]
	for sync: int in [LFO.SYNC_SONG, LFO.SYNC_NOTE]:
		var on := 5000
		var out := render(tremolo(sync, 0.5), [[on, 2 * SR]], tempi, 2 * SR, 4096, 93.0)
		var origin_beat := 0.0 if sync == LFO.SYNC_SONG else float(on) / SR * 2.0
		# Edges every quarter beat from origin_beat, at 120 before the change and at 90 after.
		var wanted: Array = []
		for k in range(1, 40):
			var beat := origin_beat + 0.25 * k
			var frame := roundi(beat * SR / 2.0) if beat < beat_at else roundi(at + (beat - beat_at) * SR / 1.5)
			if frame >= on + 200 and frame < 2 * SR - 200:
				wanted.append(frame)
		var found := edges(out, on + 200, 2 * SR - 200)
		check("tempo change: the tremolo goes on, on the new grid (sync %d)" % sync, near(found, wanted), str(found))

	# No jump in a smooth tremolo.
	var smooth := sine([], param(0.5, lfo(LFO.SYNC_SONG, 1.0), 0.4))
	var out := render(smooth, [[0, SR * 2]], tempi, SR)
	var steady := largest_step(out, 1000, at - 100)
	check("tempo change: no click in the tremolo", largest_step(out, at - 100, at + 2000) < steady * 1.15,
			"%f against %f" % [largest_step(out, at - 100, at + 2000), steady])

	# A jump of the position does not move a tremolo that counts from its note.
	var jumped := render(tremolo(LFO.SYNC_NOTE, 0.5), [[5000, 2 * SR]], [[120.0, at, 17.3]], 2 * SR, 4096, 93.0)
	var half := 0.25 * 0.5 * SR
	var kept := edges(jumped, 5200, 2 * SR - 200)
	check("a new position: SYNC_NOTE goes on as it was", near(kept, grid(5200, 2 * SR - 200, 5000, half)), str(kept))

	# Echoes of a held note: the read position crossfades to its new place.
	for kind: String in ["DelayEffect", "TapeDelay", "PingPongDelay"]:
		var held := sine([echo(0.75, 0.5, kind)])
		var wet := render(held, [[0, SR * 4]], [[93.0, SR * 2, 4.0]], SR * 3, 4096, 57.3)
		var before := largest_step(wet, SR, SR * 2 - 100)
		var after := largest_step(wet, SR * 2 - 100, SR * 2 + 4000)
		check("tempo change mid-echo without a click: " + kind, after < before * 1.2, "%f against %f" % [after, before])

	# A note after the change echoes at the new time, on a voice that has echoed before.
	var dry := render(click([]), [[60000, 60200]], [], 2 * SR)
	var out2 := render(click([echo(0.5)]), [[1000, 1200], [60000, 60200]], tempi, 2 * SR)
	var found := echo_delay(out2, dry, 60000)
	check("tempo change: the next echo takes the new time", absi(found - roundi(SR / 3.0)) <= 1, str(found))

func test_blocks() -> void:
	var filter := LowPassFilter.new()
	filter.get_parameter("cutoff").base_value = 900.0
	filter.get_parameter("cutoff").source = lfo(LFO.SYNC_SONG, 0.25)
	filter.get_parameter("cutoff").mod_amount = 700.0
	var sound := sine([filter, echo(0.75, 0.4)], param(0.5, lfo(LFO.SYNC_NOTE, 0.5), 0.3))
	var master_echo := echo(0.5, 0.3, "PingPongDelay")
	sound.master_effect_chain = chain([master_echo])
	var tempi: Array = [[97.0, 0, 0.0], [141.0, 21111, 0.7], [80.0, 40003, 3.0]]
	var notes: Array = [[100, 20000], [25000, 50000]]
	var whole := render(sound, notes, tempi, SR * 2, 512)
	check("block test makes sound", peak(whole, 0, SR) > 0.1, "")
	for block: int in [64, 333, 4096]:
		var other := render(sound, notes, tempi, SR * 2, block)
		check("blocks of %d as of 512" % block, other == whole, str(largest_difference(whole, other)))

	# The resonator engine keeps time its own way.
	var string := ResonatorSynthConfiguration.new()
	var gate := LowPassFilter.new()
	gate.get_parameter("cutoff").base_value = 1500.0
	gate.get_parameter("cutoff").source = lfo(LFO.SYNC_SONG, 0.25, 1)
	gate.get_parameter("cutoff").mod_amount = 1400.0
	string.effect_chain = chain([gate])
	whole = render(string, notes, tempi, SR, 512)
	check("resonator block test makes sound", peak(whole, 0, SR) > 0.05, str(peak(whole, 0, SR)))
	for block: int in [64, 333, 4096]:
		var other := render(string, notes, tempi, SR, block)
		check("resonator: blocks of %d as of 512" % block, other == whole, str(largest_difference(whole, other)))

# A mono voice: a legato note goes on counting from the first one, a mono note starts over. Both
# glide, and the music's grid is the same for either.
func test_mono_glide() -> void:
	var half := 0.25 * 0.5 * SR
	for mode: int in [SynthConfiguration.VOICE_MONO, SynthConfiguration.VOICE_LEGATO]:
		var found := {}
		for sync: int in [LFO.SYNC_NOTE, LFO.SYNC_SONG]:
			var sound := tremolo(sync, 0.5)
			sound.voice_mode = mode as SynthConfiguration.VoiceMode
			sound.glide_time = 0.05
			var mixer := SynthOfflineMixer.new()
			mixer.init(SR)
			mixer.add_track(sound, 4)
			mixer.schedule_note(0, 93.0, 1.0, 5000, 40000)
			mixer.schedule_note(0, 96.0, 1.0, 20000, SR)
			found[sync] = edges(mixer.render(SR), 5200, SR - 200)
		var start := 5000.0 if mode == SynthConfiguration.VOICE_LEGATO else 20000.0
		var wanted := grid(5200, 20000, 5000.0, half) + grid(20100, SR - 200, start, half)
		check("mono glide, voice mode %d: SYNC_NOTE" % mode, near(found[LFO.SYNC_NOTE], wanted),
				"%s, wanted %s" % [found[LFO.SYNC_NOTE], wanted])
		check("mono glide, voice mode %d: SYNC_SONG" % mode, near(found[LFO.SYNC_SONG], grid(5200, SR - 200, 0.0, half)),
				str(found[LFO.SYNC_SONG]))

	# A legato note after a tempo change: the beats are still those of the note held all along.
	var legato := tremolo(LFO.SYNC_NOTE, 0.5)
	legato.voice_mode = SynthConfiguration.VOICE_LEGATO
	var tempi: Array = [[90.0, 12000, 12000.0 / SR * 2.0]]
	var alone := edges(render(legato, [[5000, SR]], tempi, SR, 4096, 93.0), 5200, SR - 200)
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	mixer.add_track(legato, 4)
	mixer.schedule_tempo(90.0, 12000, 12000.0 / SR * 2.0)
	mixer.schedule_note(0, 93.0, 1.0, 5000, 40000)
	mixer.schedule_note(0, 96.0, 1.0, 20000, SR)
	var joined := edges(mixer.render(SR), 5200, SR - 200)
	check("legato across a tempo change keeps the beats since the first note", near(joined, Array(alone)),
			"%s, wanted %s" % [joined, alone])

# A source that follows the level, next to synced ones in the voice and the master chain.
func test_next_to_a_level_source() -> void:
	var sweep := LowPassFilter.new()
	sweep.get_parameter("cutoff").base_value = 1200.0
	sweep.get_parameter("cutoff").source = lfo(LFO.SYNC_SONG, 0.5)
	sweep.get_parameter("cutoff").mod_amount = 800.0
	var duck := echo(0.75, 0.3)
	var level := SynthLevelModSource.new()
	duck.get_parameter("mix").source = level
	duck.get_parameter("mix").mod_amount = 0.4
	var sound := click([])
	sound.master_effect_chain = chain([sweep, duck])
	var notes: Array = [[1000, 1200], [30000, 30200]]
	var tempi: Array = [[97.0, 0, 0.0], [141.0, 21111, 0.7]]
	var whole := render(sound, notes, tempi, SR, 512)
	check("level source and synced master effects make sound", peak(whole, 0, SR) > 0.1, str(peak(whole, 0, SR)))
	for block: int in [64, 333, 4096]:
		check("level source: blocks of %d as of 512" % block, render(sound, notes, tempi, SR, block) == whole, "")
	var note := SynthOfflineRenderer.render_note_stereo(sound, 69.0, 1.0, 1.0, 0.01, SR, 512, 90.0)
	check("level source: the echo is at the renderer's tempo", peak(note, int(0.5 * SR) - 20, int(0.5 * SR) + 300) > 0.02
			and peak(note, int(0.375 * SR) - 20, int(0.375 * SR) + 300) < 0.005,
			"%f %f" % [peak(note, int(0.5 * SR) - 20, int(0.5 * SR) + 300), peak(note, int(0.375 * SR) - 20, int(0.375 * SR) + 300)])

func test_saved_and_copied() -> void:
	var sound := sine([echo(0.75, 0.4, "TapeDelay")], param(0.5, lfo(LFO.SYNC_NOTE, 0.5), 0.3))
	var path := DIR + "/sound.tres"
	ResourceSaver.save(sound, path)
	var loaded: VASynthConfiguration = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	check("save and load", loaded.amplitude_modulation.source.sync == LFO.SYNC_NOTE
			and loaded.amplitude_modulation.source.beats == 0.5
			and loaded.effect_chain.effects[0].delay_beats == 0.75, "")
	var copy := sound.effect_chain.duplicate(true)
	check("Resource.duplicate keeps delay_beats", copy.effects[0].delay_beats == 0.75, "")
	var notes: Array = [[0, 20000]]
	var tempi: Array = [[100.0, 0, 0.0]]
	check("a loaded sound renders the same", render(loaded, notes, tempi, SR) == render(sound, notes, tempi, SR), "")

func test_bad_values() -> void:
	var l := lfo(LFO.SYNC_SONG, 2.0)
	for bad: float in [0.0, -1.0, NAN, INF]:
		l.beats = bad
	check("bad LFO beats are refused", l.beats == 2.0, str(l.beats))
	l.beats = 1000.0
	check("LFO beats are held to 64", l.beats == 64.0, str(l.beats))
	var e := echo(0.5)
	for bad: float in [-1.0, NAN, INF]:
		e.delay_beats = bad
	check("bad delay_beats are refused", e.delay_beats == 0.5, str(e.delay_beats))
	for kind: String in ["ReverseDelay", "CombFilterDelay"]:
		var other: SynthAudioEffect = ClassDB.instantiate(kind)
		other.set("delay_beats", 1.0)
		var listed := other.get_property_list().any(func(p: Dictionary) -> bool: return p.name == "delay_beats" and p.usage != 0)
		check(kind + " has no delay_beats", other.get("delay_beats") == 0.0 and not listed, str(other.get("delay_beats")))
	var third := lfo(LFO.SYNC_SONG, 0.33333)
	check("a third typed as 0.33333 is a third", absf(third.beats - 1.0 / 3.0) < 1e-6, str(third.beats))
	third.beats = 0.3
	check("other beats are kept", absf(third.beats - 0.3) < 1e-6, str(third.beats))
	var player := AudioSynthPlayer.new()
	check("tempo defaults to 120", player.tempo == 120.0, str(player.tempo))
	for bad: float in [0.0, 0.5, 1001.0, -90.0, NAN, INF]:
		player.tempo = bad
	check("bad tempo is refused", player.tempo == 120.0, str(player.tempo))
	player.free()
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	check("bad schedule_tempo is refused", not mixer.schedule_tempo(0.0, 0, 0.0)
			and not mixer.schedule_tempo(120.0, 0, NAN) and mixer.schedule_tempo(120.0, -500, 0.0), "")

# --- the player, mixed by hand ------------------------------------------------------------------

# Call with the AudioServer locked.
func mix(player: AudioSynthPlayer, frames: int) -> PackedVector2Array:
	var out := PackedVector2Array()
	while out.size() < frames:
		out.append_array(player.get_stream_playback().render_offline(mini(512, frames - out.size())))
	return out

func test_player() -> void:
	var rate := int(AudioServer.get_mix_rate())
	var sound := sine([echo(0.5, 0.4)], param(0.5, lfo(LFO.SYNC_SONG, 0.5), 0.4))
	var player := AudioSynthPlayer.new()
	player.configuration = sound
	player.polyphony = 4
	root.add_child(player)
	player.tempo = 90.0

	var mixer := SynthOfflineMixer.new()
	mixer.init(rate)
	mixer.add_track(sound, 4)
	mixer.schedule_tempo(90.0, 0, 0.0)
	mixer.schedule_tempo(150.0, 20000, 7.0)
	mixer.schedule_note(0, 69.0, 1.0, 3000, 30000)
	var wanted := mixer.render(rate)

	AudioServer.lock()
	player.restart_stream()
	player.schedule_note(69, 1.0, 3000, 30000)
	player.schedule_tempo(150.0, 20000, 7.0)
	var live := mix(player, rate)
	AudioServer.unlock()
	check("live mixed by hand is the offline mix", live == wanted, str(largest_difference(live, wanted)))
	check("tempo reads back the scheduled one", player.tempo == 150.0, str(player.tempo))

	# restart_stream() and play() keep the tempo; beat 0 is the new stream's first frame.
	for how: String in ["restart_stream", "play"]:
		var again := SynthOfflineMixer.new()
		again.init(rate)
		again.add_track(sound, 4)
		again.schedule_tempo(150.0, 0, 0.0)
		again.schedule_note(0, 69.0, 1.0, 3000, 30000)
		var expected := again.render(rate)
		AudioServer.lock()
		player.call(how)
		player.schedule_note(69, 1.0, 3000, 30000)
		var after := mix(player, rate)
		AudioServer.unlock()
		check("after %s() the tempo stays and beat 0 is frame 0" % how, after == expected,
				str(largest_difference(after, expected)))
	player.stop()
	player.free()

# The position of a held note on the player, after mixing `frames` more. Call with the server locked.
func position(player: AudioSynthPlayer, note: SynthNoteContext, frames: int) -> float:
	mix(player, frames)
	return note.get_beat_position()

func held(player: AudioSynthPlayer) -> SynthNoteContext:
	var note := player.get_context()
	player.play_note_on_context(note, 69.0, 1.0)
	return note

func test_position() -> void:
	var rate := AudioServer.get_mix_rate()
	var player := AudioSynthPlayer.new()
	player.configuration = sine()
	root.add_child(player)
	AudioServer.lock()
	player.restart_stream()
	var note := held(player)
	var at := position(player, note, 20000)
	check("120 BPM from frame 0", absf(at - 20000 * 2.0 / rate) < 1e-6, str(at))
	player.tempo = 150.0
	at = position(player, note, 10000)
	var wanted := (20000 * 2.0 + 10000 * 2.5) / rate
	check("player.tempo while playing keeps the position", absf(at - wanted) < 1e-6, "%f, wanted %f" % [at, wanted])
	# A position given for a frame that has passed counts from that frame.
	check("schedule_tempo for a past frame", player.schedule_tempo(90.0, 1000, 4.0), "")
	at = position(player, note, 10000)
	wanted = 4.0 + 39000 * 1.5 / rate
	check("a late anchor stays on its frame", absf(at - wanted) < 1e-6, "%f, wanted %f" % [at, wanted])
	var refused := 0
	for i in 1500:
		if not player.schedule_tempo(100.0 + i % 2, 1 << 40, 0.0):
			refused += 1
	check("schedule_tempo says when the queue is full", refused > 0 and refused < 1500, str(refused))
	AudioServer.unlock()
	player.stop()
	player.free()

	# The resonator engine times its samples itself: the position is that of the last one.
	var string := AudioSynthPlayer.new()
	string.configuration = ResonatorSynthConfiguration.new()
	root.add_child(string)
	AudioServer.lock()
	string.restart_stream()
	var plucked := held(string)
	var at_string := position(string, plucked, 4096)
	AudioServer.unlock()
	check("resonator: the position is its own sample's", absf(at_string - 4095 * 2.0 / rate) < 1e-7,
			"%.8f, wanted %.8f" % [at_string, 4095 * 2.0 / rate])
	string.stop()
	string.free()

# A transport of one's own, on a clock the test moves.
func test_transport() -> void:
	var player := AudioSynthPlayer.new()
	player.configuration = sine()
	root.add_child(player)
	var transport := SynthTransport.new()
	root.add_child(transport)
	transport.players.append(player)
	var clock := [0]
	transport.frame_source = func() -> int: return clock[0]
	var run := func(beats: float, cps: float) -> void:
		transport.beats_per_cycle = beats
		transport.reset_tempo(cps)
		transport.start()
		player.tempo = 77.0
		clock[0] += 20000
		transport.poll_window()
	run.call(4.0, 0.5)
	check("a transport gives its tempo", player.tempo == 120.0, str(player.tempo))
	run.call(0.0, 0.5)
	check("beats_per_cycle 0 leaves the tempo alone", player.tempo == 77.0, str(player.tempo))
	run.call(4.0, 8.0) # 1920 BPM
	check("a tempo above 1000 BPM is not passed on", player.tempo == 77.0, str(player.tempo))
	# 1000 BPM is a rounding step above it after cycles per second and back.
	run.call(4.0, 1000.0 / 60.0 / 4.0)
	check("a transport passes on 1000 BPM", player.tempo == 1000.0, str(player.tempo))
	# A full queue: the tempo follows once there is room.
	run.call(4.0, 0.5)
	AudioServer.lock()
	var slots := player.get_free_event_slots()
	for i in slots:
		player.schedule_gain_ramp(1.0, 1 << 40, 0)
	transport.set_cps(0.75)
	clock[0] += 200000
	transport.poll_window()
	clock[0] += 1000
	transport.poll_window()
	var waiting := player.tempo
	player.restart_stream() # Empties the queue
	transport.poll_window(1.0)
	check("a transport tries again after a full queue", slots > 0 and waiting == 120.0 and player.tempo == 180.0,
			"%d %s %s" % [slots, waiting, player.tempo])
	AudioServer.unlock()
	run.call(4.0, 0.5)
	player.stop()
	transport.set_cps(0.75)
	clock[0] += 200000
	transport.poll_window()
	check("a stopped player is not started for a tempo", not player.playing and player.tempo == 180.0,
			"%s %s" % [player.playing, player.tempo])
	transport.stop()
	transport.free()
	player.free()

# --- cues ---------------------------------------------------------------------------------------

const CUE := "tempo 90\nstate a:\n  note(\"a4 ~ e4 ~\").s(\"wob\")\n  note(\"a5 ~ ~ ~\").s(\"echo\")\n"

func catalog() -> CueCatalog:
	var wob := sine([], param(0.0, adsr(0.002, 0.01, 1.0), 0.5))
	var filter := LowPassFilter.new()
	filter.get_parameter("cutoff").base_value = 1200.0
	filter.get_parameter("cutoff").source = lfo(LFO.SYNC_SONG, 0.5)
	filter.get_parameter("cutoff").mod_amount = 1000.0
	wob.effect_chain = chain([filter])
	ResourceSaver.save(wob, DIR + "/wob.tres")
	ResourceSaver.save(click([echo(0.75, 0.4)]), DIR + "/echo.tres")
	return CatalogScript.from_dict({"version": 1, "instruments": {
		"wob": {"config": DIR + "/wob.tres", "polyphony": 4},
		"echo": {"config": DIR + "/echo.tres", "polyphony": 4},
	}})

# Plays the cue's players by hand, one mix step at a time, for `seconds`; at `faster` frames it calls
# set_tempo twice. Returns the sum of the players from their frame 0.
func play_cue(cp: CuePlayer, seconds: float, faster := -1, one_shot := false) -> Dictionary:
	var out := PackedVector2Array()
	var shots := PackedVector2Array()
	var shot: Dictionary = {}
	var echoes := PackedVector2Array() # The echo instrument alone
	AudioServer.lock()
	cp.play()
	var total := int(seconds * cp.transport.sample_rate)
	var changed := false
	while out.size() < total:
		cp._pump()
		if faster >= 0 and not changed and out.size() >= faster:
			changed = true
			cp.set_tempo(200.0) # Replaced before a poll hands it out
			cp.set_tempo(135.0)
		if one_shot and shot.is_empty() and out.size() >= 20000:
			shot = cp.play_quantized("echo", 81, "beat")
			shot["at"] = out.size()
		var block := PackedVector2Array()
		block.resize(512)
		for key: String in cp.players:
			var part := mix(cp.players[key], 512)
			for i in 512:
				block[i] += part[i]
			if key == "a/echo":
				echoes.append_array(part)
		out.append_array(block)
		if shot.has("at"):
			shots.append_array(mix(cp._one_shots.players["echo"], 512))
	AudioServer.unlock()
	var origin := cp.transport.origin_frame
	cp.stop()
	return {"out": out, "echoes": echoes, "origin": origin, "shots": shots, "shot": shot}

func test_cue() -> void:
	var cat := catalog()
	check("catalog of saved patches", cat.errors.is_empty(), str(cat.errors))
	var rate := int(AudioServer.get_mix_rate())
	var rendered := RendererScript.render(CUE, {"duration_cycles": 2, "sample_rate": rate, "tail_sec": 0.0}, cat)
	check("cue renders", rendered.ok, str(rendered.diagnostics))
	var wanted: PackedVector2Array = rendered.frames
	var beat := 60.0 / 90.0 * rate
	# The echo instrument's first echo, three quarters of a beat after its note.
	check("cue_render: the echo is three quarters of a beat at tempo 90",
			peak(wanted, int(0.75 * beat) - 20, int(0.75 * beat) + 300) > 0.05, "")

	var cp := CuePlayer.new()
	cp.catalog = cat
	cp.lookahead = 0.2
	root.add_child(cp)
	check("cue loads", cp.load_source(CUE).is_empty(), str(cp.diagnostics))
	for run in 2:
		# Fresh players: a voice's delay line keeps what it held when the cue stopped.
		cp.load_source(CUE)
		var played := play_cue(cp, 2.8)
		var live: PackedVector2Array = played.out
		var difference := largest_difference(live.slice(0, played.origin + int(2.5 * rate)), wanted, played.origin)
		check("cue live is cue_render (play %d)" % (run + 1), difference < 0.0001 and peak(live, 0, live.size()) > 0.1,
				str(difference))

	cp.load_source(CUE)
	var played := play_cue(cp, 7.0, int(1.0 * rate))
	var origin: int = played.origin
	check("cue: set_tempo reaches the players", cp.players["a/wob"].tempo == 135.0, str(cp.players["a/wob"].tempo))
	# The new tempo starts at bar 1: there the echo of the bar's note is 3/4 of a shorter beat.
	var bar := origin + roundi(4.0 * beat)
	var fast := roundi(60.0 / 135.0 * rate)
	var echoes: PackedVector2Array = played.echoes
	var note_at := first_over(echoes, bar - 100, 0.05)
	var echo_at := first_over(echoes, note_at + fast / 2, 0.05)
	check("cue after set_tempo: the note is on the new bar", absi(note_at - bar) <= 40, str(note_at - bar))
	check("cue after set_tempo: the echo is on the new grid", absi(echo_at - note_at - roundi(0.75 * fast)) <= 3,
			"%d, wanted %d" % [echo_at - note_at, roundi(0.75 * fast)])

	# A one-shot joins on the music's grid, with the music's tempo for its effects.
	cp.load_source(CUE) # Back to the cue's own tempo
	played = play_cue(cp, 4.0, -1, true)
	var shot: Dictionary = played.shot
	check("one-shot scheduled", shot.get("scheduled", false), str(shot))
	var one: AudioSynthPlayer = cp._one_shots.players["echo"]
	check("one-shot player has the cue's tempo", one.tempo == 90.0, str(one.tempo))
	var shots: PackedVector2Array = played.shots
	var first := first_over(shots, 0, 0.02)
	var second := first_over(shots, first + int(0.5 * beat), 0.02)
	check("one-shot echo is 3/4 of a beat at tempo 90", first >= 0 and absi(second - first - roundi(0.75 * beat)) <= 3,
			"%d, wanted %d" % [second - first, roundi(0.75 * beat)])
	cp.queue_free()

# A cue in 3/4: a cycle is three beats.
const WALTZ := "tempo 90 3/4\nstate a:\n  note(\"a4 ~ e4\").s(\"wob\")\n  note(\"a5 ~ ~\").s(\"echo\")\n"

func cue_player(source: String) -> CuePlayer:
	var cp := CuePlayer.new()
	cp.catalog = catalog()
	cp.lookahead = 0.2
	root.add_child(cp)
	cp.load_source(source)
	return cp

# Mixes the cue's players by one block. Call with the AudioServer locked.
func advance(cp: CuePlayer, extra: Array = []) -> void:
	cp._pump()
	for key: String in cp.players:
		mix(cp.players[key], 512)
	for other: AudioSynthPlayer in extra:
		mix(other, 512)

# The beat position of the music at the transport's clock.
func music_beat(cp: CuePlayer) -> float:
	var t := cp.transport
	return t.frame_to_cycle(t.now_frame() - t.origin_frame) * t.beats_per_cycle

func test_three_four() -> void:
	var rate := int(AudioServer.get_mix_rate())
	var rendered := RendererScript.render(WALTZ, {"duration_cycles": 2, "sample_rate": rate, "tail_sec": 0.0}, catalog())
	var cp := cue_player(WALTZ)
	var played := play_cue(cp, 4.3)
	var difference := largest_difference((played.out as PackedVector2Array).slice(0, played.origin + 4 * rate),
			rendered.frames, played.origin)
	check("3/4 cue live is cue_render", rendered.ok and difference < 0.0001, str(difference))
	cp.load_source(WALTZ)
	AudioServer.lock()
	cp.play()
	var note := held(cp.players["a/wob"])
	for i in 100:
		advance(cp)
	var at := note.get_beat_position()
	var wanted := float(100 * 512 - cp.transport.origin_frame) * 1.5 / rate
	check("3/4: three beats to a bar at 90 BPM", absf(at - wanted) < 1e-4, "%f, wanted %f" % [at, wanted])
	AudioServer.unlock()
	cp.stop()
	cp.free()

# A cue whose tempo glides: the sounds' echoes and LFOs follow the same map live and in a render.
const CHANGING := "tempo 90\nparam d = 1\ntransition a -> b on bar tempo 1\nstate a:\n  note(\"a4 ~ e4 ~\").s(\"wob\")\n  note(\"a5 ~ ~ ~\").s(\"echo\")\nstate b tempo 150:\n  note(\"a4 ~ e4 ~\").s(\"wob\")\n  note(\"a5 ~ ~ ~\").s(\"echo\")\nwhen d > 0.5 for 1: a -> b\n"

func test_changing_tempo() -> void:
	var rate := int(AudioServer.get_mix_rate())
	var rendered := RendererScript.render(CHANGING, {"duration_cycles": 3, "sample_rate": rate, "tail_sec": 0.0}, catalog())
	var cp := cue_player(CHANGING)
	var played := play_cue(cp, 6.5)
	var frames: int = mini(rendered.frames.size(), 6 * rate)
	var difference := largest_difference((played.out as PackedVector2Array).slice(0, played.origin + frames),
			rendered.frames.slice(0, frames), played.origin)
	check("a cue with a changing tempo is cue_render", rendered.ok and difference < 0.0001 and cp.players["b/wob"].tempo == 150.0,
			"%s %f %s" % [rendered.ok, difference, cp.players["b/wob"].tempo])
	cp.free()

func test_thousand() -> void:
	var fast := CUE.replace("tempo 90", "tempo 1000")
	var cat := catalog()
	var rate := int(AudioServer.get_mix_rate())
	var rendered := RendererScript.render(fast, {"duration_cycles": 4, "sample_rate": rate, "tail_sec": 0.0}, cat)
	var cp := cue_player(fast)
	var played := play_cue(cp, 0.6)
	check("a cue at 1000 BPM gives it to its players", cp.players["a/wob"].tempo == 1000.0, str(cp.players["a/wob"].tempo))
	var difference := largest_difference((played.out as PackedVector2Array).slice(0, played.origin + rate / 2),
			rendered.frames, played.origin)
	check("cue_render at 1000 BPM is the live cue", rendered.ok and difference < 0.0001, str(difference))
	cp.free()

func test_one_shot_positions() -> void:
	var cp := cue_player(CUE)
	AudioServer.lock()
	cp.play()
	for i in 100:
		advance(cp)
	# Made well after the music started: its clock is far from the music's.
	cp.play_quantized("echo", 81, "beat")
	var one: AudioSynthPlayer = cp._one_shots.players["echo"]
	var note := held(one)
	for i in 50:
		advance(cp, [one])
	var at := note.get_beat_position()
	check("a one-shot's player is at the music's position", absf(at - music_beat(cp)) < 1e-4,
			"%f, music %f" % [at, music_beat(cp)])
	# A tempo set and taken back before its bar is scheduled must not reach anyone.
	cp.set_tempo(200.0)
	advance(cp, [one])
	cp.set_tempo(90.0)
	for i in 300:
		advance(cp, [one])
	check("a tempo taken back never reaches the players", cp.players["a/wob"].tempo == 90.0 and one.tempo == 90.0,
			"%s %s" % [cp.players["a/wob"].tempo, one.tempo])
	cp.set_tempo(135.0)
	for i in 400:
		advance(cp, [one])
	note = held(one)
	for i in 20:
		advance(cp, [one])
	at = note.get_beat_position()
	check("after set_tempo() a one-shot is still in step", one.tempo == 135.0 and absf(at - music_beat(cp)) < 1e-4,
			"%s: %f, music %f" % [one.tempo, at, music_beat(cp)])
	AudioServer.unlock()
	cp.stop()
	cp.free()

# Frames between the first two echoes of a one-shot played without music.
func shot_echo(cp: CuePlayer) -> int:
	AudioServer.lock()
	var one: AudioSynthPlayer = cp._one_shots.players["echo"]
	one.stop() # play_quantized() starts it again, with an empty queue
	cp.play_quantized("echo", 81, "now")
	var out := mix(one, int(2.5 * AudioServer.get_mix_rate()))
	AudioServer.unlock()
	var first := first_over(out, 0, 0.02)
	return first_over(out, first + 4000, 0.02) - first

func test_one_shots_without_music() -> void:
	var rate := AudioServer.get_mix_rate()
	var cp := CuePlayer.new()
	cp.catalog = catalog()
	root.add_child(cp)
	cp.prepare_one_shots(["echo"])
	for case: Array in [["its cue", 90.0], ["another cue", 60.0], ["set_tempo() while stopped", 150.0]]:
		if case[0] == "set_tempo() while stopped":
			cp.set_tempo(case[1])
		else:
			cp.load_source(CUE.replace("tempo 90", "tempo %d" % int(case[1])))
		var wanted := roundi(0.75 * 60.0 / case[1] * rate)
		var found := shot_echo(cp)
		check("one-shot without music has the tempo of " + case[0], absi(found - wanted) <= 3,
				"%d, wanted %d" % [found, wanted])
	cp.stop()
	cp.free()

func _initialize() -> void:
	DirAccess.make_dir_recursive_absolute(DIR)
	test_echo_times()
	test_limits()
	test_modulated_delay_time()
	test_tremolo_phase()
	test_tempo_change()
	test_blocks()
	test_mono_glide()
	test_next_to_a_level_source()
	test_saved_and_copied()
	test_bad_values()

var _frames := 0

# The player and cue checks need the tree to be running.
func _process(_delta: float) -> bool:
	_frames += 1
	if _frames < 3:
		return false
	if _frames == 3:
		test_player()
		test_position()
		test_transport()
		test_cue()
		test_three_four()
		test_thousand()
		test_changing_tempo()
		test_one_shot_positions()
		test_one_shots_without_music()
	for file: String in DirAccess.get_files_at(DIR):
		DirAccess.remove_absolute(DIR + "/" + file)
	DirAccess.remove_absolute(DIR)
	finish()
	return true
