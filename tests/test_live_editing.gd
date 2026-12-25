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
	if _wall > 120.0:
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
func edited(config: SynthConfiguration, edit: Callable) -> String:
	var copy: SynthConfiguration = config.duplicate_deep(Resource.DEEP_DUPLICATE_ALL)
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
	var text := edited(config, func(c: SynthConfiguration) -> void: c.get_parameter("amplitude").base_value = 0.25)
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
	copy.set_meta(&"synth_live_path", path)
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
	var bad := [["cue", []], ["cue", [1, 2]], ["sound", ["a"]], ["sound", ["a", 3]], ["other", ["a", "b"]], ["cue", ["x".repeat(5000), ""]]]
	check("bad messages are refused", bad.all(func(m: Array) -> bool: return not Live.receive(m[0], m[1])))
	var path := "user://live_bad.tres"
	var config := saved_sound(path)
	var player := player_of(config)
	var before := Live.snapshot(config)
	check("a sound that cannot be read changes nothing", not Live.receive("sound", [path, "not a resource"]) and Live.snapshot(config) == before)
	root.remove_child(player)
	player.free()
	check("a path that nothing plays is silently fine", Live.receive("sound", ["user://nothing.tres", "x"]))

# --- the debugger link ----------------------------------------------------------------------

# Starts this Godot again with --remote-debug to a server here, sends it an edit as the editor does
# and lets it report through a file.
func test_over_the_debugger() -> void:
	var path := "user://live_wire.tres"
	var config := saved_sound(path)
	var text := edited(config, func(c: SynthConfiguration) -> void: c.get_parameter("amplitude").base_value = 0.375)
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
