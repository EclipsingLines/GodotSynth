extends SceneTree
# Editing while the game runs: CuePlayer.reload_source(), the game's handlers for what the editor
# sends about cues and sounds (live/synth_live_game.gd), and at the end a second Godot that takes a
# message over a real debugger link.
# The cue checks run on a clock the test moves (SynthTransport.frame_source) with _process() called
# by hand, as in test_cue_change.gd.
# Run: bash tests/verify.sh --no-build tests/test_live_editing.gd

const PlayerScript = preload("res://addons/godot_synth/cue/cue_player.gd")
const Live = preload("res://addons/godot_synth/live/synth_live_game.gd")
const RATE := 44100

# 240 bpm in 4/4: a bar is 44100 frames. State "two" has a progression of four bars.
const A := """tempo 240
param heat 0..1 = 0.1
state one:
  note("36").s("bass")
state two:
  note("48 50 52 55").s("pad").slow(4)
  note("36").s("bass")
transition one -> two on bar
"""

# Records the notes given to the sink: [track, on frame, note].
class Spy extends CueLiveSink:
	var notes: Array = []
	func note(track: String, number: float, velocity: float, on_frame: int, off_frame: int, controls: Dictionary) -> void:
		notes.append([track, origin_frame + on_frame, roundi(number)])
		super.note(track, number, velocity, on_frame, off_frame, controls)

var failures: Array[String] = []
var clock := 0
var _wall := 0.0

func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ": " + detail)
	if not ok:
		failures.append(name)

func _initialize() -> void:
	_run()

func _process(delta: float) -> bool:
	_wall += delta
	if _wall > 400.0:
		check("test finished in time", false, "timeout")
		quit(1)
		return true
	return false

func _run() -> void:
	await process_frame
	await process_frame
	test_reload()
	test_reload_cases()
	test_cue_message()
	test_around_the_boundary()
	test_chords()
	test_waiting()
	test_stop_and_play()
	test_sound_parts()
	test_after_the_commit()
	test_numbers()
	test_waiting_change()
	await test_catalog_patch()
	await test_layered()
	await test_drum_kit()
	test_recipe()
	await test_effect_slot()
	await test_live_voice()
	test_no_warnings()
	test_tracker()
	await test_sound_base_values()
	await test_sound_structure()
	test_sound_copies()
	test_bad_messages()
	await test_over_the_debugger()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)

# --- cues ----------------------------------------------------------------------------------

func _clock() -> int:
	return clock

func make(source: String, path: String = "") -> CuePlayer:
	var cp: CuePlayer = PlayerScript.new()
	root.add_child(cp)
	cp.set_process(false)
	if path == "":
		cp.load_source(source)
	else:
		write(path, source)
		cp.load_cue(path)
	if not cp.is_loaded():
		print("FAIL test cue loads: ", cp.diagnostics)
		failures.append("load")
	cp.transport.frame_source = _clock
	cp._music.mix_times_source = func() -> Vector2: return Vector2.ZERO
	cp._music.ticks_source = func() -> int: return 1_000_000 + roundi(clock * 1000000.0 / RATE)
	cp._music.latency_source = func() -> float: return 0.0
	clock = 1000
	return cp

func drop(cp: CuePlayer) -> void:
	cp.stop()
	root.remove_child(cp)
	cp.free()

func write(path: String, text: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)
	file.close()

func spy_on(deck: CueDeck) -> Spy:
	var spy := Spy.new()
	spy.tracks = deck.sink.tracks
	spy.groups = deck.sink.groups
	spy.origin_frame = deck.sink.origin_frame
	spy.clock = deck.sink.clock
	deck.sink = spy
	deck.conductor.sink = spy
	deck.conductor.scheduler.sink = spy
	return spy

func run_to(cp: CuePlayer, frame: int) -> void:
	while clock < frame:
		clock = mini(frame, clock + 1024)
		cp._process(0.0)

func at(cp: CuePlayer, c: float) -> int:
	return cp.transport.cycle_to_absolute_frame(c)

# The pad notes of a list, in order: "note@bar", bars counted from `zero`.
func pads(notes: Array, zero: int) -> Array:
	return notes.filter(func(n: Array) -> bool: return n[0].ends_with("pad")).map(
			func(n: Array) -> String: return "%d@%d" % [n[2], roundi((n[1] - zero) / float(RATE))])

# Plays A into state "two", which is entered on bar 1, up to half way through its bar `bar`.
func into_two(cp: CuePlayer, bar: int) -> Spy:
	cp.play()
	var spy := spy_on(cp._deck)
	cp._process(0.0)
	cp.set_state("two")
	cp.set_param("heat", 0.7)
	run_to(cp, at(cp, 1.0 + bar + 0.5))
	return spy

func test_reload() -> void:
	var cp := make(A)
	var old := into_two(cp, 1)
	var zero := at(cp, 0.0)
	var found := cp.reload_source(A.replace("48 50 52 55", "60 62 64 67").replace("= 0.1", "= 0.3"))
	check("reload: no diagnostics, and the change waits for the next bar", found.is_empty() and cp._next != null and cp._next_at == 3.0,
			"%s %s" % [found, cp._next_at])
	var new := spy_on(cp._next)
	run_to(cp, zero + 6 * RATE)
	check("reload: the state and params are kept", cp.get_state() == "two" and is_equal_approx(cp.get_param("heat"), 0.7),
			"%s %f" % [cp.get_state(), cp.get_param("heat")])
	check("reload: the old text plays up to the boundary", pads(old.notes, zero) == ["48@1", "50@2"], str(pads(old.notes, zero)))
	check("reload: the new one goes on at the third bar of the progression", pads(new.notes, zero).slice(0, 3) == ["64@3", "67@4", "60@5"],
			str(pads(new.notes, zero)))
	var basses := (old.notes + new.notes).filter(func(n: Array) -> bool: return n[0].ends_with("bass")).map(
			func(n: Array) -> int: return n[1] - zero)
	var gaps: Array = range(1, basses.size()).map(func(i: int) -> int: return basses[i] - basses[i - 1])
	check("reload: a note on every bar, with no gap and no double", basses.size() >= 6 and gaps.min() == RATE and gaps.max() == RATE, str(basses))
	check("reload: the beats go on inside the state", absf(cp.get_heard_cycle() - 5.0) < 0.1, str(cp.get_heard_cycle()))
	# A second reload composes with the first.
	cp.reload_source(A)
	var third := spy_on(cp._next)
	run_to(cp, zero + 9 * RATE)
	check("reload: twice keeps the place in the progression", pads(third.notes, zero).slice(0, 2) == ["55@8", "48@9"] \
			or pads(third.notes, zero).slice(0, 2) == ["52@7", "55@8"], str(pads(third.notes, zero)))
	drop(cp)

func test_reload_cases() -> void:
	# Errors keep the old cue.
	var cp := make(A)
	var old := into_two(cp, 0)
	var found := cp.reload_source("tempo 240\nstate two:\n  note(\"48\").s(\"nothing_like_it\")\n")
	check("errors: they come back", not found.is_empty() and found[0]["severity"] == "error", str(found))
	var before := old.notes.size()
	run_to(cp, at(cp, 4.0))
	check("errors: the old cue plays on", cp._next == null and old.notes.size() > before and cp.get_state() == "two", str(cp.get_state()))

	# Saved twice before the boundary: the last text.
	cp.reload_source(A.replace("48 50 52 55", "60 62 64 67"))
	cp.reload_source(A.replace("48 50 52 55", "72 74 76 79"))
	var new := spy_on(cp._next)
	run_to(cp, at(cp, 4.0) + 3 * RATE)
	var notes: Array = pads(new.notes, 0).map(func(s: String) -> int: return s.get_slice("@", 0).to_int())
	check("two quick saves: the last text plays", not notes.is_empty() and notes.min() >= 72 and cp.get_pending_cue() == null, str(notes))
	drop(cp)

	# The state is gone: the first one, from its beginning.
	cp = make(A)
	into_two(cp, 0)
	cp.reload_source("tempo 240\nstate other:\n  note(\"60 62\").s(\"pad\").slow(2)\n")
	new = spy_on(cp._next)
	run_to(cp, at(cp, 2.0) + RATE)
	check("state gone: the first state from its beginning", cp.get_state() == "other" and pads(new.notes, 0)[0] == "60@2",
			"%s %s" % [cp.get_state(), pads(new.notes, 0)])
	drop(cp)

	# A switch that waits, and a tempo the game has set.
	cp = make(A)
	cp.play()
	cp._process(0.0)
	cp.set_tempo(120.0)
	run_to(cp, at(cp, 1.0) + 1000)
	cp.set_state("two")
	cp.reload_source(A.replace("48 50", "60 62"))
	run_to(cp, at(cp, 3.0))
	check("a waiting switch and the game's tempo are carried", cp.get_state() == "two" and is_equal_approx(cp.get_tempo(), 120.0),
			"%s %f" % [cp.get_state(), cp.get_tempo()])
	drop(cp)

	# Without a tempo of the game's, the file's new tempo counts.
	cp = make(A)
	cp.play()
	cp._process(0.0)
	cp.reload_source(A.replace("tempo 240", "tempo 180"))
	run_to(cp, at(cp, 2.0))
	check("a new tempo line is heard", is_equal_approx(cp.get_tempo(), 180.0), str(cp.get_tempo()))
	drop(cp)

	# While stopped, and then played.
	cp = make(A)
	cp.set("params/heat", 0.9)
	cp.set("state", "two")
	cp.reload_source(A.replace("48 50", "60 62"))
	var playing := cp.is_playing()
	cp.play()
	cp._process(0.0)
	check("stopped: not started; play() plays the new text with what was set", not playing and cp.get_state() == "two" \
			and is_equal_approx(cp.get_param("heat"), 0.9) and cp._deck.source.contains("60 62"), "%s %f" % [cp.get_state(), cp.get_param("heat")])
	drop(cp)

func test_cue_message() -> void:
	var path := "user://live_test.cue"
	var cp := make(A, path)
	var held := load(path) as CueFile
	var other := make(A)
	cp.play()
	other.play()
	var newer := A.replace("48 50", "60 62")
	check("cue message: taken", Live.receive("cue", [path, newer]))
	check("cue message: the player of that file changes, another does not", cp.get_pending_cue() != null and other.get_pending_cue() == null)
	check("cue message: the loaded CueFile has the new text", held.source == newer)
	Live.receive("cue", [path, A.replace("48 50", "72 74")])
	check("cue message: a second one takes the first one's place", cp.get_pending_cue().source.contains("72 74") and cp.get_pending_cue() == held)
	cp.stop()
	cp.change_source(A)
	Live.receive("cue", ["user://somewhere_else.cue", newer])
	check("cue message: a path that matches nothing changes nothing", cp.get_pending_cue() == null and cp._deck.source == A)
	drop(cp)
	drop(other)

	# The assigned resource of a player that has not loaded it.
	var assigned: CuePlayer = PlayerScript.new()
	assigned.cue = held
	root.add_child(assigned)
	Live.receive("cue", [path, newer])
	assigned.load_assigned()
	check("cue message: load_assigned() gives the new text", assigned._deck.source == newer)
	drop(assigned)

# --- sounds --------------------------------------------------------------------------------

func saved_sound(path: String) -> VASynthConfiguration:
	var config := VASynthConfiguration.new()
	config.set_preset(ClassDB.instantiate(&"VADefaultPreset"))
	ResourceSaver.save(config, path)
	return load(path)

# The text the editor would send after `edit` changed a copy of the sound.
func edited(config: SynthConfiguration, edit: Callable) -> Variant:
	var copy: SynthConfiguration = config.duplicate_deep(Resource.DEEP_DUPLICATE_INTERNAL)
	edit.call(copy)
	return Live.serialize(copy)

func player_of(config: SynthConfiguration) -> AudioSynthPlayer:
	var player := AudioSynthPlayer.new()
	player.configuration = config
	root.add_child(player)
	return player

func wait_mixed(player: AudioSynthPlayer, frames: int) -> void:
	var goal := player.get_mixed_frames() + frames
	var deadline := Time.get_ticks_msec() + 5000
	while player.get_mixed_frames() < goal and Time.get_ticks_msec() < deadline:
		await process_frame

func hold(player: AudioSynthPlayer) -> SynthNoteContext:
	var note := player.get_context()
	player.play_note_on_context(note, 57.0, 1.0)
	return note

func test_sound_base_values() -> void:
	var path := "user://live_sound.tres"
	var config := saved_sound(path)
	var player := player_of(config)
	hold(player)
	await wait_mixed(player, 4096)
	var voices := player.get_active_voice_count()
	var parameter := config.get_parameter("amplitude")
	var text : Variant = edited(config, func(c: SynthConfiguration) -> void: c.get_parameter("amplitude").base_value = 0.25)
	check("base value: taken", Live.receive("sound", [path, text]))
	await wait_mixed(player, 4096)
	check("base value: the configuration and its parameter are the same objects, with the new value",
			player.configuration == config and config.get_parameter("amplitude") == parameter and is_equal_approx(parameter.base_value, 0.25),
			str(parameter.base_value))
	check("base value: the held note goes on", voices >= 1 and player.get_active_voice_count() == voices,
			"%d %d" % [voices, player.get_active_voice_count()])
	root.remove_child(player)
	player.free()

func test_sound_structure() -> void:
	var path := "user://live_structure.tres"
	var config := saved_sound(path)
	var player := player_of(config)
	hold(player)
	await wait_mixed(player, 4096)
	var delay := func(c: SynthConfiguration) -> void:
		var chain := EffectChain.new()
		chain.add_effect(ClassDB.instantiate(&"DelayEffect"))
		c.effect_chain = chain
		c.voice_mode = SynthConfiguration.VOICE_MONO
	Live.receive("sound", [path, edited(config, delay)])
	check("structure: the same resource now has the effect", player.configuration == config and config.effect_chain != null \
			and config.effect_chain.get_effects().size() == 1 and config.voice_mode == SynthConfiguration.VOICE_MONO)
	await wait_mixed(player, 2 * RATE)
	check("structure: the held note was released", player.get_active_voice_count() == 0, str(player.get_active_voice_count()))
	check("structure: the effect's parameter can be edited live", player.has_parameter("fx0.mix") or player.has_parameter("fx0.feedback"))

	# A macro's default, and an edit inside an effect.
	var macro := func(c: SynthConfiguration) -> void:
		var m := SynthMacro.new()
		m.name = "bright"
		c.macros = [m] as Array[SynthMacro]
	Live.receive("sound", [path, edited(config, macro)])
	var kept: SynthMacro = config.macros[0]
	Live.receive("sound", [path, edited(config, func(c: SynthConfiguration) -> void: c.macros[0].default_value = 0.8)])
	check("a macro's default is taken without assigning again", config.macros[0] == kept and is_equal_approx(kept.default_value, 0.8),
			str(kept.default_value))
	root.remove_child(player)
	player.free()

func test_sound_copies() -> void:
	# A sound saved inside a scene.
	var scene_path := "user://live_scene.tscn"
	var made := AudioSynthPlayer.new()
	var inner := VASynthConfiguration.new()
	inner.set_preset(ClassDB.instantiate(&"VADefaultPreset"))
	made.configuration = inner
	var packed := PackedScene.new()
	packed.pack(made)
	ResourceSaver.save(packed, scene_path)
	made.free()
	var player: AudioSynthPlayer = (load(scene_path) as PackedScene).instantiate()
	root.add_child(player)
	var config := player.configuration
	check("sub-resource: it has a path of the scene", config.resource_path.begins_with(scene_path + "::"), config.resource_path)
	var louder := func(c: SynthConfiguration) -> void: c.get_parameter("amplitude").base_value = 0.125
	Live.receive("sound", [config.resource_path, edited(config, louder)])
	check("sub-resource: matched by it", is_equal_approx(config.get_parameter("amplitude").base_value, 0.125))
	root.remove_child(player)
	player.free()

	# A copy that remembers where it is from, with a trim, as a cue instrument's patch.
	var path := "user://live_patch.tres"
	var patch := saved_sound(path)
	var copy: SynthConfiguration = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE_DEEP)
	copy.headroom_db = 6.0
	copy.set_meta(&"synth_live_trim_db", -6.0)
	var of_copy := player_of(copy)
	var of_patch := player_of(patch)
	Live.receive("sound", [path, edited(patch, louder)])
	check("a copy and the original both change, each its own parameter",
			is_equal_approx(copy.get_parameter("amplitude").base_value, 0.125) and is_equal_approx(patch.get_parameter("amplitude").base_value, 0.125)
			and copy.get_parameter("amplitude") != patch.get_parameter("amplitude"))
	check("the copy keeps its trim", is_equal_approx(copy.headroom_db, 6.0) and is_equal_approx(patch.headroom_db, 0.0),
			"%f %f" % [copy.headroom_db, patch.headroom_db])
	for p: AudioSynthPlayer in [of_copy, of_patch]:
		root.remove_child(p)
		p.free()

func test_bad_messages() -> void:
	var bad := [["cue", []], ["cue", [1, 2]], ["sound", ["a"]], ["sound", ["a", 3]], ["sound", ["a", "text"]], ["other", ["a", "b"]], ["cue", ["x".repeat(5000), ""]]]
	check("bad messages are refused", bad.all(func(m: Array) -> bool: return not Live.receive(m[0], m[1])))
	var path := "user://live_bad.tres"
	var config := saved_sound(path)
	var player := player_of(config)
	var before := Live.snapshot(config)
	var junk := [{}, {"nodes": 3}, {"nodes": [[1, 2]]}, {"nodes": [["Node", "", "", {}]]}]
	junk.append({"nodes": [["VASynthConfiguration", "", "", {"output_bus": "x".repeat(Live.MAX_SIZE)}]]})
	check("a sound that cannot be read changes nothing", junk.all(func(d: Dictionary) -> bool: return not Live.receive("sound", [path, d])) \
			and Live.snapshot(config) == before)
	root.remove_child(player)
	player.free()
	check("a path that nothing plays is silently fine", Live.receive("sound", ["user://nothing.tres", Live.serialize(VASynthConfiguration.new())]))

# --- a reload changes nothing but the text -------------------------------------------------

const SWITCHES := """tempo 240
param heat 0..1 = 0
state one:
  note("36").s("bass")
state two:
  note("50 51 52 53").s("pad").slow(4)
  note("37").s("bass")
transition one -> two on bar
"""
const SYNC := """tempo 240
state one:
  note("40 41 42 43").s("pad").slow(4)
state two:
  note("50 51 52 53").s("pad").slow(4)
transition one -> two on bar sync
"""
const OUTRO := """tempo 240
state one:
  note("40 41 42 43").s("pad").slow(4)
  outro 2:
    note("70 71").s("lead").slow(2)
state two:
  note("50").s("pad")
transition one -> two on bar
"""
const LAYERED := """tempo 240
param heat 0..1 = 0
state one:
  note("36").s("bass")
  layer drums when heat > 0.5:
    note("60").s("pad")
  layer tense when heat > 0.7 fade 3:
    note("61").s("lead")
"""
const INTRO := """tempo 240
state one:
  note("40").s("pad")
state two:
  intro 4:
    note("70 71 72 73").s("lead").slow(4)
  note("50 51").s("pad").slow(2)
transition one -> two on bar
"""

const CHORDS := """tempo 240
key C:major
chords "<0 5 3 4>"
state one:
  n("0").chord().s("pad")
state two:
  chords "<1 4 0>"
  n("0 1").chord().s("lead")
transition one -> two on bar
"""

# Plays `source`, does each [cycle, Callable(cp)] of `steps` there, and returns every note as
# "frame:track:note", every state_changed and where it ends up. With `reload_at`, the same text is
# reloaded there, which must change none of it.
func story(source: String, steps: Array, reload_at: float, until: float) -> Dictionary:
	var cp := make(source)
	var events: Array = []
	cp.state_changed.connect(func(from: String, to: String) -> void: events.append(from + ">" + to))
	cp.play()
	var spies: Array = [spy_on(cp._deck)]
	cp._process(0.0)
	var zero := at(cp, 0.0)
	var all := steps.duplicate()
	if reload_at >= 0.0:
		all.append([reload_at, func(p: CuePlayer) -> void:
			p.reload_source(source + "\n")
			spies.append(spy_on(p._next))])
	all.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
	for step: Array in all:
		run_to(cp, zero + roundi(step[0] * RATE))
		step[1].call(cp)
	run_to(cp, zero + roundi(until * RATE))
	var notes: Array = []
	for spy: Spy in spies:
		for n: Array in spy.notes:
			if n[1] < zero + roundi(until * RATE):
				notes.append("%.2f:%s:%d" % [(n[1] - zero) / float(RATE), n[0].get_slice("/", 1), n[2]])
	notes.sort()
	# A layer is a gain, not notes: ask which are on.
	var out := {"notes": notes, "layers": Array(cp.conductor.get_layers_on()), "events": events, "state": cp.get_state(), "tempo": cp.get_tempo(),
			"reloaded": cp._deck.source.ends_with("\n\n")}
	drop(cp)
	return out

func same(name: String, source: String, steps: Array, reload_at: float, until: float) -> void:
	var plain := story(source, steps, -1.0, until)
	var with := story(source, steps, reload_at, until)
	var differ: Array = []
	for key: String in ["notes", "layers", "events", "state", "tempo"]:
		if plain[key] != with[key]:
			differ.append("%s: %s, with a reload %s" % [key, plain[key], with[key]])
	check(name, with["reloaded"] and differ.is_empty(), "reloaded %s; %s" % [with["reloaded"], "; ".join(differ)])

func to(state: String) -> Callable:
	return func(cp: CuePlayer) -> void: cp.set_state(state)

func heat(value: float) -> Callable:
	return func(cp: CuePlayer) -> void: cp.set_param("heat", value)

func test_around_the_boundary() -> void:
	same("set_state() while a reload waits", SWITCHES, [[1.6, to("two")]], 1.3, 7.0)
	same("set_tempo() while a reload waits", SWITCHES, [[1.5, func(cp: CuePlayer) -> void: cp.set_tempo(120.0)]], 1.3, 7.0)
	same("a switch on the reload's bar line", SWITCHES, [[1.3, to("two")]], 1.6, 7.0)
	same("a \"when\" rule's switch on it", SWITCHES + "when heat > 0.5: one -> two\n", [[1.3, heat(1.0)]], 1.6, 7.0)
	same("a switch due after it", SWITCHES.replace("on bar", "on 4 bars"), [[1.3, to("two")]], 1.6, 8.0)
	same("a sync switch", SYNC, [[1.2, to("two")]], 1.5, 8.0)
	same("an outro ahead", OUTRO, [[1.3, to("two")]], 1.5, 8.0)
	same("a reload during the outro", OUTRO, [[1.3, to("two")]], 2.3, 8.0)
	same("a crossfade", SWITCHES.replace("on bar", "on bar fade 3"), [[1.3, to("two")]], 2.5, 8.0)
	same("a fill", SWITCHES.replace("on bar", "on 4 bars fill note(\"80*4\").s(\"lead\")"), [[1.3, to("two")]], 3.4, 8.0)
	# Back within the threshold's margin, a layer that is on stays on: only the latch knows.
	same("layers that are on", LAYERED, [[0.5, heat(0.6)], [1.2, heat(0.499)]], 2.3, 6.0)
	same("a layer that fades in", LAYERED, [[0.5, heat(1.0)]], 1.5, 8.0)
	same("the intro of a state entered before", INTRO, [[0.3, to("two")]], 2.3, 9.0)

# chord() lines stay on the chord of the progression they are at.
func test_chords() -> void:
	var plain := story(CHORDS, [], -1.0, 8.0)
	var roots: Array = plain["notes"].map(func(n: String) -> String: return n.get_slice(":", 2))
	check("chords: the progression moves", roots.slice(0, 5) == ["48", "57", "53", "55", "48"], str(roots))
	same("chord() on the right chord after a reload", CHORDS, [], 1.4, 8.0)
	same("and in a state with its own chords", CHORDS, [[0.5, to("two")]], 3.4, 8.0)
	same("and after a sync switch", CHORDS.replace("on bar", "on bar sync"), [[1.5, to("two")]], 3.4, 8.0)
	# An edited progression goes on at the same bar of it.
	var cp := make(CHORDS)
	cp.play()
	cp._process(0.0)
	run_to(cp, at(cp, 1.4))
	cp.reload_source(CHORDS.replace("<0 5 3 4>", "<0 1 2 3>"))
	var new := spy_on(cp._next)
	run_to(cp, at(cp, 1.4) + 3 * RATE)
	var after: Array = new.notes.map(func(n: Array) -> int: return n[2])
	check("chords: an edited progression goes on from the bar it is at", after.slice(0, 2) == [52, 53], str(after))
	drop(cp)

const TEMPOS := """tempo 240
param heat 0..1 = 0
state one:
  note("36").s("bass")
state two tempo 180:
  note("50 51").s("pad").slow(2)
transition one -> two on bar
"""

func tempo(bpm: float) -> Callable:
	return func(cp: CuePlayer) -> void: cp.set_tempo(bpm)

# Plays `source` to `ask`, asks for "two", reloads at `reload` and returns the player at `until`.
func reloaded_while_switching(source: String, options: Dictionary, until: float, ask: float = 1.3, reload: float = 1.5) -> CuePlayer:
	var cp := make(source)
	cp.play()
	cp._process(0.0)
	run_to(cp, at(cp, ask))
	cp.set_state("two")
	run_to(cp, at(cp, reload))
	cp.reload_source(source + "\n", options)
	run_to(cp, at(cp, until))
	return cp

func test_waiting() -> void:
	same("a state with a tempo of its own", TEMPOS, [[0.3, to("two")]], 3.4, 12.0)
	same("set_tempo() in such a state", TEMPOS, [[0.3, to("two")], [2.3, tempo(120.0)]], 3.4, 14.0)
	same("a tempo glide", TEMPOS.replace("on bar", "on bar tempo 3"), [[1.3, to("two")]], 3.3, 12.0)
	var cp := reloaded_while_switching(TEMPOS.replace("on bar", "on bar tempo 3"), {}, 3.0)
	check("a tempo glide is waited for", cp._next != null and not cp._next_committed and cp._next_at >= 4.0, str(cp._next_at))
	drop(cp)
	cp = make(LAYERED)
	cp.play()
	cp._process(0.0)
	run_to(cp, at(cp, 1.5))
	cp.set_param("heat", 1.0)
	run_to(cp, at(cp, 1.8))
	cp.reload_source(LAYERED + "\n")
	run_to(cp, at(cp, 3.0))
	check("a layer's fade is waited for", cp._next != null and not cp._next_committed and cp._next_at >= 4.0, str(cp._next_at))
	drop(cp)
	same("a \"when\" rule's \"for\" counts on", SWITCHES + "when heat > 0.5 for 4: one -> two\n", [[0.3, heat(1.0)]], 2.3, 9.0)

	# In a state entered later, the new count starts there: the "for" moves with it.
	same("and in a state entered later", SWITCHES + "when heat > 0.5 for 4: two -> one\n", [[1.3, to("two")], [3.3, heat(1.0)]], 5.3, 12.0)

	for options: Dictionary in [{"at": "now"}, {"at": "beat"}, {"at": "bar"}, {"at": "2 bars"}, {"at": "4 beats"},
			{"fade": 2}, {"params": {"heat": 0.25}}, {"at": "now", "fade": 1}]:
		var began := Time.get_ticks_msec()
		cp = reloaded_while_switching(SWITCHES, options, 7.0)
		var took := Time.get_ticks_msec() - began
		check("reload_source(%s) with a switch waiting" % str(options), cp.get_pending_cue() == null and cp.get_state() == "two" \
				and cp._deck.source.ends_with("\n\n") and took < 8000, "%s %s %d ms" % [cp.get_pending_cue() == null, cp.get_state(), took])
		drop(cp)
	cp = reloaded_while_switching(SWITCHES, {"state": "one"}, 4.0, 0.3, 2.5)
	check("reload_source() with \"state\" starts that state", cp.get_state() == "one" and cp._deck.from_cycle == 0.0, cp.get_state())
	drop(cp)

	# A game that always has a switch waiting: the wait ends, and the switches go on as before.
	var busy: Array = []
	for bar in range(1, 24):
		busy.append([bar + 0.5, to("two" if bar % 2 == 1 else "one")])
	same("a switch that always waits does not hold a reload for ever", SWITCHES + "transition two -> one on bar\n", busy, 1.3, 26.0)
	cp = make(SWITCHES + "transition two -> one on bar\n")
	cp.play()
	cp._process(0.0)
	run_to(cp, at(cp, 1.3))
	cp.reload_source(SWITCHES + "transition two -> one on bar\n\n")
	for step: Array in busy:
		run_to(cp, at(cp, 0.0) + roundi(step[0] * RATE))
		step[1].call(cp)
		if cp._deck.source.ends_with("\n\n"):
			break
	check("and it arrives while the switches still wait", cp._deck.source.ends_with("\n\n") and cp.get_pending_state() != "" and clock > 17 * RATE,
			"%s %f" % [cp._deck.source.ends_with("\n\n"), clock / float(RATE)])
	drop(cp)

# Loads `source` from a file on 8 bar switches, saves a new text while a switch waits, and leaves
# the player just after, with the save waiting.
func saved_while_waiting(path: String) -> CuePlayer:
	var cp := make(SWITCHES.replace("on bar", "on 8 bars"), path)
	cp.play()
	cp._process(0.0)
	run_to(cp, at(cp, 1.3))
	cp.set_state("two")
	Live.receive("cue", [path, SWITCHES.replace("on bar", "on 8 bars").replace("50 51", "60 61")])
	run_to(cp, at(cp, 2.3))
	return cp

func test_stop_and_play() -> void:
	var path := "user://live_stop.cue"
	var cp := saved_while_waiting(path)
	cp.set_tempo(120.0)
	cp.stop()
	cp.set("params/heat", 0.6)
	cp.play()
	check("stop() and play() while a save waits: the new text", cp._deck.source.contains("60 61") and cp.is_playing() \
			and is_equal_approx(cp.get_tempo(), 120.0) and is_equal_approx(cp.get_param("heat"), 0.6),
			"%s %f %f" % [cp._deck.source.contains("60 61"), cp.get_tempo(), cp.get_param("heat")])
	drop(cp)
	cp = saved_while_waiting(path)
	cp.play()
	check("play() while a save waits: the new text", cp._deck.source.contains("60 61") and cp.is_playing())
	drop(cp)
	cp = saved_while_waiting(path)
	cp.stop()
	cp.load_source(SWITCHES)
	cp.play()
	check("another cue loaded by the game wins", cp._deck.source == SWITCHES)
	drop(cp)
	cp = saved_while_waiting(path)
	cp.change_source(SWITCHES)
	cp.stop()
	cp.play()
	check("stop() drops the game's change_cue(), not the saved text", cp._deck.source.contains("60 61"))
	drop(cp)
	cp = saved_while_waiting(path)
	paused = true
	cp._process(0.0)
	paused = false
	run_to(cp, at(cp, 9.0) + 2 * RATE)
	check("paused while a save waits: it still comes", cp._deck.source.contains("60 61") and cp.get_state() == "two")
	drop(cp)

	var held := CueFile.new()
	held.source = SWITCHES
	held.take_over_path("user://live_assigned.cue")
	var assigned: CuePlayer = PlayerScript.new()
	assigned.cue = held
	root.add_child(assigned)
	assigned.load_assigned()
	assigned.play()
	Live.receive("cue", [held.resource_path, SWITCHES.replace("50 51", "60 61")])
	assigned.stop()
	assigned.play()
	check("an assigned cue: play() has the new text", assigned._deck.source.contains("60 61"))
	drop(assigned)

# Inside a sound: an imported asset goes by its path, and another sound with a file of its own is
# brought up to date with it.
func test_sound_parts() -> void:
	var icon: Resource = load("res://addons/godot_synth/icons/synth_player.svg")
	var sent: Variant = Live._encode([icon], [], {})
	var back: Array = Live._decode(sent, [], {}, false)
	check("an imported asset goes by its path", sent[0] == {"@load": icon.resource_path} and back[0] == icon, str(sent))
	var layer_path := "user://live_part.tres"
	var path := "user://live_whole.tres"
	var part := saved_sound(layer_path)
	var made := SynthLayeredConfiguration.new()
	var layer := SynthLayer.new()
	layer.configuration = part
	made.layers = [layer] as Array[SynthLayer]
	ResourceSaver.save(made, path)
	var whole: SynthLayeredConfiguration = load(path)
	var player := player_of(whole)
	var was := amplitude(part)
	part.get_parameter("amplitude").base_value = 0.7
	var content := Live.serialize(whole)
	part.get_parameter("amplitude").base_value = was
	Live.receive("sound", [path, content])
	check("a sound inside a sound is brought up to date with it", is_equal_approx(amplitude(part), 0.7), str(amplitude(part)))
	free_node(player)
	var deep: Array = []
	for i in 3000:
		deep.append(["EffectChain", "", "", {"effects": [{"@res": i + 1}]}])
	var cut := Live._build(deep, 0, {}, false) as EffectChain
	check("a sound nested far too deep is cut off", cut != null)

# The boundary is committed a little before it is heard: requests from then on count too.
func test_after_the_commit() -> void:
	var cp := make(SWITCHES)
	cp.play()
	cp._process(0.0)
	run_to(cp, at(cp, 1.3))
	cp.reload_source(SWITCHES + "\n")
	run_to(cp, at(cp, 1.9))
	var committed := cp._next != null and cp._next_committed
	cp.set_state("two")
	cp.set_tempo(120.0)
	var pending := cp.get_pending_state()
	run_to(cp, at(cp, 1.9) + 6 * RATE)
	check("set_state() and set_tempo() after the commit", committed and pending == "two" and cp.get_state() == "two" \
			and is_equal_approx(cp.get_tempo(), 120.0), "%s %s %s %f" % [committed, pending, cp.get_state(), cp.get_tempo()])
	drop(cp)

func test_numbers() -> void:
	var cp := make(SWITCHES)
	var bars: Array = []
	var beats: Array = []
	cp.play()
	cp._process(0.0)
	run_to(cp, at(cp, 0.5))
	cp.set_state("two")
	run_to(cp, at(cp, 2.5))
	cp.bar.connect(func(i: int) -> void: bars.append(i))
	cp.beat.connect(func(i: int, b: int) -> void: beats.append(i * 4 + b))
	cp.reload_source(SWITCHES + "\n")
	run_to(cp, at(cp, 2.5) + 3 * RATE)
	# "two" began on bar 1, which is bar 0 of the new count.
	check("bar and beat numbers go on from the state's first bar", bars.slice(0, 2) == [2, 3] \
			and beats.slice(-6) == range(beats[-1] - 5, beats[-1] + 1) and beats.min() >= 8, "%s %s" % [bars, beats])
	drop(cp)

func test_waiting_change() -> void:
	var path_a := "user://live_a.cue"
	var path_b := "user://live_b.cue"
	write(path_b, "tempo 240\nstate one:\n  note(\"62\").s(\"pad\")\nstate two:\n  note(\"63\").s(\"pad\")\n")
	var cp := make(SWITCHES, path_a)
	var other := load(path_b) as CueFile
	cp.play()
	cp._process(0.0)
	cp.change_cue(other, {"at": "4 bars", "fade": 2, "state": "two"})
	Live.receive("cue", [path_a, SWITCHES + "\n"])
	check("a save of the running cue leaves a change to another one alone", cp.get_pending_cue() == other and cp._next_at == 4.0,
			"%s %s" % [cp.get_pending_cue() == other, cp._next_at])
	Live.receive("cue", [path_b, other.source.replace("63", "65")])
	var pending := cp._next
	check("a save of the waiting cue keeps its options", pending != null and cp._next_at == 4.0 and cp._next_fade == 2.0 \
			and pending.options["state"] == "two" and pending.source.contains("65"))
	run_to(cp, at(cp, 4.0) + 3 * RATE)
	check("and it arrives in the asked state", cp.get_state() == "two", cp.get_state())
	drop(cp)

# --- catalog patches, layers, recipes, effects ----------------------------------------------

func louder_to(value: float) -> Callable:
	return func(c: SynthConfiguration) -> void: c.get_parameter("amplitude").base_value = value

func amplitude(config: SynthConfiguration) -> float:
	return config.get_parameter("amplitude").base_value

func free_node(node: Node) -> void:
	root.remove_child(node)
	node.free()

func test_catalog_patch() -> void:
	var path := "user://live_catalog.tres"
	var patch := saved_sound(path)
	var cp: CuePlayer = PlayerScript.new()
	cp.catalog = CueCatalog.from_dict({"version": 1, "instruments": {"patchy": {"config": "res://x.tres", "trim_db": -4}}})
	# from_dict() takes res:// only; the test's file is in user://.
	cp.catalog._inst["patchy"]["config"] = path
	root.add_child(cp)
	var found := cp.load_source("state a:\n  note(\"48\").s(\"patchy\")\n")
	var player: AudioSynthPlayer = cp.players.values()[0] if not cp.players.is_empty() else null
	if player == null:
		check("catalog patch: loaded", false, str(found))
	else:
		Live.receive("sound", [path, edited(patch, louder_to(0.3))])
		check("catalog patch: the cue's player takes the edit and keeps its trim", is_equal_approx(amplitude(player.configuration), 0.3) \
				and is_equal_approx(player.configuration.headroom_db, 4.0), "%f %f" % [amplitude(player.configuration), player.configuration.headroom_db])
	free_node(cp)
	await process_frame

func test_layered() -> void:
	var layer_path := "user://live_layer.tres"
	var path := "user://live_layered.tres"
	var layer_sound := saved_sound(layer_path)
	var made := SynthLayeredConfiguration.new()
	var layer := SynthLayer.new()
	layer.configuration = layer_sound
	made.layers = [layer] as Array[SynthLayer]
	ResourceSaver.save(made, path)
	var layered: SynthLayeredConfiguration = load(path)
	var player := player_of(layered)
	hold(player)
	await wait_mixed(player, 4096)
	Live.receive("sound", [layer_path, edited(layer_sound, louder_to(0.2))])
	await wait_mixed(player, 2 * RATE)
	check("layered: an edit of a layer's file assigns the layered sound again", is_equal_approx(amplitude(layer_sound), 0.2) \
			and player.get_active_voice_count() == 0, "%f %d" % [amplitude(layer_sound), player.get_active_voice_count()])
	var wider := func(c: SynthConfiguration) -> void: c.voice_mode = SynthConfiguration.VOICE_MONO
	Live.receive("sound", [path, edited(layered, wider)])
	check("layered: a structural edit keeps the layer that is the file's", layered.voice_mode == SynthConfiguration.VOICE_MONO \
			and layered.layers[0].configuration == layer_sound)
	Live.receive("sound", [layer_path, edited(layer_sound, louder_to(0.3))])
	check("layered: so a later edit of the file reaches it", is_equal_approx(amplitude(layered.layers[0].configuration), 0.3),
			str(amplitude(layered.layers[0].configuration)))
	free_node(player)

func test_drum_kit() -> void:
	var piece_path := "user://live_piece.tres"
	var path := "user://live_kit.tres"
	var piece_sound := saved_sound(piece_path)
	var made := SynthDrumKitConfiguration.new()
	var piece := SynthDrumKitPiece.new()
	piece.key = 57
	piece.configuration = piece_sound
	made.pieces = [piece] as Array[SynthDrumKitPiece]
	ResourceSaver.save(made, path)
	var kit: SynthDrumKitConfiguration = load(path)
	var player := player_of(kit)
	hold(player)
	await wait_mixed(player, 4096)
	Live.receive("sound", [piece_path, edited(piece_sound, louder_to(0.2))])
	await wait_mixed(player, 2 * RATE)
	check("drum kit: an edit of a piece's file assigns the kit again", is_equal_approx(amplitude(piece_sound), 0.2) \
			and player.get_active_voice_count() == 0, "%f %d" % [amplitude(piece_sound), player.get_active_voice_count()])
	free_node(player)

func test_recipe() -> void:
	var path := "user://live_recipe.tres"
	var made := SynthSfxRecipe.new()
	made.configuration = saved_sound("user://live_recipe_source.tres").duplicate_deep(Resource.DEEP_DUPLICATE_ALL)
	ResourceSaver.save(made, path)
	var recipe: SynthSfxRecipe = load(path)
	var sfx := SynthSfxPlayer.new()
	root.add_child(sfx)
	sfx.prepare(recipe)
	var config: SynthConfiguration = recipe.configuration
	var engine: Object = sfx._banks[recipe.get_instance_id()]["engines"][0]
	Live.receive("sound", [config.resource_path, edited(config, louder_to(0.4))])
	var after: Object = sfx._banks[recipe.get_instance_id()]["engines"][0]
	check("a sound inside a recipe: edited, and the sound effect player prepared again", config.resource_path.contains("::") \
			and is_equal_approx(amplitude(config), 0.4) and after != engine, "%s %f %s" % [config.resource_path, amplitude(config), after != engine])
	free_node(sfx)

func test_effect_slot() -> void:
	var path := "user://live_slots.tres"
	var made := VASynthConfiguration.new()
	var chain := EffectChain.new()
	chain.add_effect(ClassDB.instantiate(&"DelayEffect"))
	chain.add_effect(ClassDB.instantiate(&"DelayEffect"))
	made.effect_chain = chain
	ResourceSaver.save(made, path)
	var config: SynthConfiguration = load(path)
	var player := player_of(config)
	hold(player)
	await wait_mixed(player, 4096)
	var name: String = config.effect_chain.get_effects()[1].get_parameters().keys()[0]
	var mix := func(c: SynthConfiguration, i: int) -> float: return c.effect_chain.get_effects()[i].get_parameters()[name].base_value
	var first: float = mix.call(config, 0)
	var second: float = mix.call(config, 1)
	var edit := func(c: SynthConfiguration) -> void: c.effect_chain.get_effects()[1].get_parameters()[name].base_value = second * 0.5 + 0.01
	Live.receive("sound", [path, edited(config, edit)])
	check("an effect's base value goes to the right slot, live", is_equal_approx(mix.call(config, 1), second * 0.5 + 0.01) \
			and mix.call(config, 0) == first and player.get_active_voice_count() >= 1, "%s %f %f" % [name, mix.call(config, 0), mix.call(config, 1)])
	free_node(player)

# The held voice itself takes a new base value, not only the resource.
func test_live_voice() -> void:
	var path := "user://live_voice.tres"
	var made := VASynthConfiguration.new()
	# Without its envelope, the amplitude is the base value alone.
	made.get_parameter("amplitude").source = null
	made.get_parameter("amplitude").base_value = 0.8
	ResourceSaver.save(made, path)
	var config: SynthConfiguration = load(path)
	var player := player_of(config)
	player.meter_enabled = true
	player.meter_release_ms = 20.0
	hold(player)
	await wait_mixed(player, RATE / 4)
	var before := player.get_level()
	Live.receive("sound", [path, edited(config, louder_to(0.0))])
	await wait_mixed(player, RATE)
	check("a base value reaches the held voice", before > 0.01 and player.get_level() < 0.001 and player.get_active_voice_count() == 1,
			"%f %f %d" % [before, player.get_level(), player.get_active_voice_count()])
	free_node(player)

class Warnings extends Logger:
	var seen: Array[String] = []
	func _log_error(_function: String, _file: String, _line: int, code: String, rationale: String,
			_editor_notify: bool, _error_type: int, _backtraces: Array[ScriptBacktrace]) -> void:
		seen.append(rationale if rationale != "" else code)

func test_no_warnings() -> void:
	var sounds: Array[SynthConfiguration] = []
	var lead := VASynthConfiguration.new()
	lead.set_preset(ClassDB.instantiate(&"LeadSynthPreset"))
	sounds.append(lead)
	for file: String in DirAccess.get_directories_at("res://addons/godot_synth/presets"):
		for name: String in DirAccess.get_files_at("res://addons/godot_synth/presets/" + file):
			if name.ends_with(".tres"):
				sounds.append(load("res://addons/godot_synth/presets/%s/%s" % [file, name]))
	var logger := Warnings.new()
	OS.add_logger(logger)
	var sent: Array = sounds.map(func(c: SynthConfiguration) -> Variant: return Live.serialize(c))
	OS.remove_logger(logger)
	check("sending a sound prints nothing", logger.seen.is_empty(), "%d, first: %s" % [logger.seen.size(), logger.seen.slice(0, 1)])
	var wrong: Array = []
	for i in sounds.size():
		var built: SynthConfiguration = Live._build(sent[i]["nodes"], 0, {}, false)
		if built == null or without_preset(built) != without_preset(sounds[i]):
			wrong.append(sounds[i].resource_path)
	check("and every shipped sound arrives as it is", sounds.size() > 20 and wrong.is_empty(), "%d sounds %s" % [sounds.size(), wrong])

# The preset slot is the inspector's alone: neither a saved file nor a sent sound keeps it.
func without_preset(config: SynthConfiguration) -> Array:
	var out := Live.snapshot(config)
	(out[0] as Dictionary).erase("/preset")
	return out

func test_tracker() -> void:
	var tracker: RefCounted = load("res://addons/godot_synth/live/synth_live_tracker.gd").new(func() -> void: pass)
	var first := "user://live_first.tres"
	var second := "user://live_second.tres"
	var config := saved_sound(first)
	tracker.track(config)
	ResourceSaver.save(config, second)
	config.take_over_path(second)
	config.get_parameter("amplitude").base_value = 0.6
	var sent: Array = tracker.take_changes(true).map(func(c: Array) -> String: return c[0])
	tracker.track(config)
	config.get_parameter("amplitude").base_value = 0.7
	sent += tracker.take_changes(true).map(func(c: Array) -> String: return c[0])
	check("\"Save As\": only the new file is sent", not first in sent and second in sent and not tracker.has(first), str(sent))
	var fresh := VASynthConfiguration.new()
	tracker.track(fresh)
	fresh.take_over_path("user://live_new.tres")
	tracker.take_changes(false)
	check("a sound shown before it had a path is followed once it has one", tracker.has("user://live_new.tres"))

# --- the debugger link ----------------------------------------------------------------------

# Starts this Godot again with --remote-debug to a server here, sends it an edit as the editor does
# and lets it report through a file.
func test_over_the_debugger() -> void:
	var path := "user://live_wire.tres"
	var config := saved_sound(path)
	var text : Variant = edited(config, func(c: SynthConfiguration) -> void: c.get_parameter("amplitude").base_value = 0.375)
	var result := "user://live_wire_result.txt"
	DirAccess.remove_absolute(result)
	var server := TCPServer.new()
	var port := 0
	for candidate: int in range(47100, 47140):
		if server.listen(candidate, "127.0.0.1") == OK:
			port = candidate
			break
	if port == 0:
		check("debugger link: a port to listen on", false)
		return
	var pid := OS.create_process(OS.get_executable_path(), ["--headless", "--audio-driver", "Dummy",
			"--path", ProjectSettings.globalize_path("res://"), "--remote-debug", "tcp://127.0.0.1:%d" % port,
			"-s", ProjectSettings.globalize_path("res://").path_join("../tests/fixtures/live_game.gd"), "--", path, result])
	var peer: StreamPeerTCP = null
	var packets := PacketPeerStream.new()
	packets.output_buffer_max_size = 1 << 23
	var deadline := Time.get_ticks_msec() + 30000
	var next_send := 0
	while Time.get_ticks_msec() < deadline and OS.is_process_running(pid):
		if peer == null and server.is_connection_available():
			peer = server.take_connection()
			packets.stream_peer = peer
		if peer != null:
			peer.poll()
			while packets.get_available_packet_count() > 0:
				packets.get_var()
			# Sent again until the game has its player in the tree.
			if FileAccess.file_exists(result) and Time.get_ticks_msec() >= next_send and peer.get_status() == StreamPeerTCP.STATUS_CONNECTED:
				next_send = Time.get_ticks_msec() + 200
				# As RemoteDebugger reads it: message, thread (1 is the main one), data.
				packets.put_var(["godot_synth:sound", 1, [path, text]])
		await process_frame
	var said := FileAccess.get_file_as_string(result)
	if OS.is_process_running(pid):
		OS.kill(pid)
	server.stop()
	check("debugger link: a game with only an AudioSynthPlayer takes the edit", said == "0.375", "'%s'" % said)
