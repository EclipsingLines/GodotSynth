extends SceneTree
# The Cue dock's "Game" view: the game's side (live/synth_live_music.gd) with real CuePlayers, the
# view with a link in memory in place of the debugger, and a saved session rendered again.
# The music runs on a clock the test moves (SynthTransport.frame_source) with _process() called by
# hand, as in test_cue_change.gd. At the end a second Godot answers a poll over a real debugger link.
# Run: bash tests/verify.sh --no-build tests/test_live_music.gd

const PlayerScript = preload("res://addons/godot_synth/cue/cue_player.gd")
const Game = preload("res://addons/godot_synth/live/synth_live_game.gd")
const Music = preload("res://addons/godot_synth/live/synth_live_music.gd")
const Recorder = preload("res://addons/godot_synth/live/synth_live_recorder.gd")
const View = preload("res://addons/godot_synth/live/synth_live_music_view.gd")
const Renderer = preload("res://addons/godot_synth/cue/cue_renderer.gd")
const Catalog = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const EditorPanel = preload("res://addons/godot_synth/cue/editor/cue_editor_panel.gd")
const RATE := 44100
const STEP := 1470   # a frame of a game at 30 fps

# 240 bpm in 4/4: a bar is 44100 frames.
const CUE := """tempo 240
key D:minor
param heat 0..1 = 0.1
param danger 0..1 = 0
state calm:
  n("0 2 4 2").scale().s("pad")
  layer drums when heat > 0.5 margin 0.1 fade 1:
    s("kick*4")
state combat:
  intro 1:
    s("snare*8")
  s("kick ~ snare ~")
  outro 1:
    s("snare*4")
state boss:
  n("0 1").scale().s("bass")
stinger hit: s("snare kick")
transition * -> combat on bar
transition * -> calm on bar fade 1
transition * -> boss on beat
when danger > 0.6 for 1: calm -> combat
when danger < 0.3 for 2: combat -> calm
"""


class Link:
	signal music_received(session_id: int, message: String, data: Array)
	var sessions: Array[int] = []
	var breaked: Array[int] = []
	var sent: Array = []       # [session, message, content]
	var deliver := true
	var current := 0

	func active_sessions() -> Array[int]:
		return sessions

	func is_breaked(id: int) -> bool:
		return id in breaked

	func send_to(id: int, message: String, data: Array) -> void:
		sent.append([id, message, data[0]])
		if deliver:
			current = id
			# Through the real handler of the game, as the debugger's message arrives.
			Game.receive(message, data.duplicate(true))

	func reply(message: String, data: Array) -> void:
		# As over the wire: a copy.
		music_received.emit(current, message, bytes_to_var(var_to_bytes(data)))

	func count(message: String) -> int:
		return sent.filter(func(s: Array) -> bool: return s[1] == message).size()


var failures: Array[String] = []
var clock := 0
var _wall := 0.0
var link: Link
var view: View


func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ": " + detail)
	if not ok:
		failures.append(name)


func _initialize() -> void:
	_run()


func _process(delta: float) -> bool:
	_wall += delta
	if _wall > 350.0:
		check("test finished in time", false, "timeout")
		quit(1)
		return true
	return false


func _run() -> void:
	await process_frame
	await process_frame
	link = Link.new()
	Music.state().reply_to = link.reply
	Music.state().immediate = true
	view = View.new()
	root.add_child(view)
	view.set_process(false)
	test_empty()
	test_polling()
	test_view_and_steering()
	test_drag()
	test_several_players()
	test_bad_messages()
	test_window_of()
	test_thinning()
	await test_session()
	test_session_late()
	test_session_play_from()
	test_session_long()
	await test_frame_end()
	test_heard_state()
	test_outro_and_pause()
	test_drag_at_a_breakpoint()
	test_views_and_link()
	test_session_every_frame()
	test_session_full()
	test_session_cue_changed()
	test_session_seed_tempo_state()
	test_session_play_from_data()
	test_session_rules_and_tape()
	test_session_late_in_outro()
	test_session_after()
	test_message()
	await test_over_the_debugger()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)


func _clock() -> int:
	return clock


func make(source: String, name: String = "Music", start: bool = true) -> CuePlayer:
	var cp: CuePlayer = PlayerScript.new()
	cp.name = name
	root.add_child(cp)
	cp.set_process(false)
	if source.is_empty():
		return cp
	var problems := cp.load_source(source)
	if not cp.is_loaded():
		check("the test cue loads", false, str(problems))
		quit(1)
	cp.transport.frame_source = _clock
	cp._music.mix_times_source = func() -> Vector2: return Vector2.ZERO
	cp._music.ticks_source = func() -> int: return 1_000_000 + roundi(clock * 1000000.0 / RATE)
	cp._music.latency_source = func() -> float: return 0.0
	clock = 1000
	if start:
		cp.play()
		cp._process(0.0)
	return cp


func drop(cp: CuePlayer) -> void:
	cp.stop()
	root.remove_child(cp)
	cp.free()


func run_for(cp: CuePlayer, bars: float) -> void:
	var end := clock + roundi(bars * RATE)
	while clock < end:
		clock = mini(end, clock + STEP)
		cp._process(0.0)


# A new game, and the view with nothing remembered.
func fresh(sessions: Array[int] = [0]) -> void:
	Music.reset()
	link.sessions = []
	view.set_link(link)
	view.poll()
	view._choice = []
	view._drop_shown()
	view.notice.text = ""
	link.sessions = sessions
	link.breaked = []
	link.deliver = true
	link.sent.clear()


# A poll after the player list is looked for anew.
func poll() -> void:
	Music.state().scanned_at = -1
	view.poll()


func status() -> String:
	return view.status_label.text


# --- the view ------------------------------------------------------------------------------

func test_empty() -> void:
	view.poll()
	check("without a link", status() == View.NO_GAME, status())
	view.set_link(link)
	poll()
	check("without a game", status() == View.NO_GAME and not view.controls.visible and view.save_button.disabled, status())
	fresh()
	poll()
	check("a game without a CuePlayer", status() == View.NO_PLAYER, status())
	link.deliver = false
	fresh()
	link.deliver = false
	poll()
	view._sessions[0]["heard"] -= 5000
	view._show()
	check("a game that does not answer", status() == View.SILENT, status())


func test_polling() -> void:
	fresh()
	view.visible = false
	for i: int in 20:
		view._process(0.2)
	check("no poll while hidden", link.sent.is_empty(), str(link.sent.size()))
	view.visible = true
	view._process(0.2)
	check("a poll when visible", link.count("music_poll") == 1, str(link.sent.size()))
	link.deliver = false
	link.sent.clear()
	for i: int in 20:
		view._process(0.2)
	check("no pile-up without an answer", link.count("music_poll") == 1, str(link.sent.size()))
	view._sessions[0]["sent"] -= int(View.TIMEOUT * 1000.0) + 1
	view._process(0.2)
	check("the next poll after the timeout", link.count("music_poll") == 2, str(link.sent.size()))
	link.breaked = [0]
	view._sessions[0]["sent"] = -1
	link.sent.clear()
	view._process(0.2)
	check("no poll at a breakpoint", link.sent.is_empty() and status() == View.PAUSED, status())


func test_view_and_steering() -> void:
	fresh()
	var idle := make("", "Idle")
	var cp := make(CUE)
	poll()
	poll()
	check("the playing player is shown", view._shown == [0, "/root/Music"], str(view._shown))
	check("both players are listed", view.chooser.item_count == 2 and view.chooser.visible
			and view.chooser.get_item_text(0) == "Idle (no cue)", str(view.chooser.item_count))
	check("states and stingers have buttons", view.controls.state_buttons.keys() == ["calm", "combat", "boss"]
			and view.controls.stinger_buttons.keys() == ["hit"], str(view.controls.state_buttons.keys()))
	run_for(cp, 0.3)
	poll()
	check("state, key and position", view.info_label.text.contains("State: calm") and view.info_label.text.contains("Key: D:minor")
			and view.controls.position_label.text.begins_with("Bar 1"), view.info_label.text + " / " + view.controls.position_label.text)
	check("play is off while playing", view.controls.play_button.disabled and not view.controls.stop_button.disabled)
	var changes: Array = []
	cp.state_changed.connect(func(from: String, to: String) -> void: changes.append(to))
	view.controls.state_buttons["combat"].pressed.emit()
	check("a state button calls set_state", cp.get_pending_state() == "combat", cp.get_pending_state())
	poll()
	var bars := view.target.get_pending_bars()
	check("the switch that waits is counted down", view.pending_label.text.begins_with("combat in 0.") and bars > 0.0 and bars < 1.0,
			view.pending_label.text)
	view.target.received_usec -= 100000
	check("and counts on between polls", view.target.get_pending_bars() < bars - 0.05, "%f %f" % [bars, view.target.get_pending_bars()])
	run_for(cp, 1.2)
	poll()
	check("the game's signal came", changes == ["combat"], str(changes))
	check("the intro is shown", view.info_label.text.contains("State: combat (intro)"), view.info_label.text)
	view.controls.stinger_buttons["hit"].pressed.emit()
	check("a stinger button calls stinger", cp.conductor.get_log().any(func(e: Dictionary) -> bool: return e["type"] == "stinger"))
	var slider: HSlider = view.controls.param_sliders["heat"]
	slider.value = 0.8
	check("a slider calls set_param", is_equal_approx(cp.get_param("heat"), 0.8), str(cp.get_param("heat")))
	view.controls.stop_button.pressed.emit()
	check("stop calls stop", not cp.is_playing())
	poll()
	check("a stopped player", status() == View.STOPPED and not view.controls.play_button.disabled
			and view.controls.state_buttons.is_empty(), status())
	view.controls.play_button.pressed.emit()
	check("play calls play", cp.is_playing())
	drop(cp)
	drop(idle)


func test_drag() -> void:
	fresh()
	var cp := make(CUE)
	poll()
	poll()
	var slider: HSlider = view.controls.param_sliders["heat"]
	link.deliver = false
	view._sessions[0]["sent"] = -1
	poll()   # on its way when the value is set
	var pending: Array = link.sent.back()
	link.deliver = true
	slider.value = 0.7
	Game.receive(pending[1], [pending[2]])
	view.controls.refresh()
	check("a value that was set is not undone by an older poll", is_equal_approx(slider.value, 0.7), str(slider.value))
	slider.drag_started.emit()
	slider.value = 0.9
	cp.set_param("heat", 0.2)   # the game writes it every frame
	poll()
	poll()
	view.controls.refresh()
	check("the game's writes do not move a slider that is held", is_equal_approx(slider.value, 0.9), str(slider.value))
	slider.drag_ended.emit(true)
	poll()
	view.controls.refresh()
	check("afterwards it shows the game's value", is_equal_approx(slider.value, 0.2), str(slider.value))
	drop(cp)


func test_several_players() -> void:
	fresh()
	var holder := Node.new()
	holder.name = "Level"
	root.add_child(holder)
	var first := make(CUE, "A", false)
	var second := make(CUE, "B")
	poll()
	check("the first one playing is chosen", view._shown == [0, "/root/B"], str(view._shown))
	view.chooser.item_selected.emit(0)
	poll()
	poll()
	check("another can be chosen", view._shown == [0, "/root/A"] and status() == View.STOPPED, str(view._shown))
	drop(first)
	poll()
	poll()
	check("while the choice is away another is shown", view._shown == [0, "/root/B"], str(view._shown))
	first = make(CUE, "A", false)
	poll()
	poll()
	check("the choice comes back with its path", view._shown == [0, "/root/A"], str(view._shown))

	# Freed between the poll and the click.
	view.chooser.item_selected.emit(view.chooser.item_count - 1)
	poll()
	poll()
	var shown: String = view._shown[1]
	var gone := first if shown == "/root/A" else second
	var kept := second if gone == first else first
	drop(gone)
	view.target.set_state("boss")
	view.target.set_param("heat", 1.0)
	view.save_session()
	check("a player freed between poll and command", view.notice.text.contains("not in the game"), view.notice.text)
	drop(kept)
	holder.free()

	# Two running games.
	fresh([0, 1])
	var cp := make(CUE)
	poll()
	poll()
	check("two games are listed", view.chooser.item_count == 2 and view.chooser.get_item_text(1).begins_with("Game 2: "),
			str(view.chooser.item_count))
	check("one is described", link.sent.any(func(s: Array) -> bool: return s[0] == 1 and s[2]["player"] == null))
	view.chooser.item_selected.emit(1)
	poll()
	poll()
	check("the other can be chosen", view._shown == [1, "/root/Music"], str(view._shown))
	link.sent.clear()
	view.target.set_state("boss")
	check("and gets the commands", link.sent.size() == 1 and link.sent[0][0] == 1, str(link.sent))
	link.sessions = [0]
	poll()
	poll()
	check("a game that ended goes", view._shown == [0, "/root/Music"] and view.chooser.item_count == 1, str(view._shown))
	link.sessions = []
	poll()
	check("the last game ended", status() == View.NO_GAME and not view.controls.visible, status())
	drop(cp)


func test_bad_messages() -> void:
	fresh()
	var cp := make(CUE)
	var bad_game := [["music_poll", []], ["music_poll", [1]], ["music_poll", [{}]], ["music_poll", [{"seq": "1", "player": 2}]],
			["music_do", [{"player": "/root/Music", "do": "param", "name": "heat", "value": NAN}]],
			["music_do", [{"player": "/root/Music", "do": "state", "name": 3}]],
			["music_do", [{"player": "/root/Music", "do": "state", "name": "nowhere"}]],
			["music_do", [{"player": "/root/Music", "do": "queue_free", "name": ""}]],
			["music_do", [{"player": "/root/Music/..", "do": "stop"}]],
			["music_do", [{"player": "Music", "do": "stop"}]],
			["music_nonsense", [{}]]]
	var taken := 0
	for message: Array in bad_game:
		taken += int(Game.receive(message[0], message[1]))
	check("the game drops what it cannot read", taken == 0 and cp.is_playing() and cp.get_param("heat") < 0.2, str(taken))
	poll()
	poll()
	var before := [view._shown.duplicate(), view.target.live.duplicate(true)]
	var seq: int = view._seq + 1
	view._seq = seq
	var bad_editor: Array = [[], [1], [{}], [{"seq": seq, "players": 3}], [{"seq": seq, "players": [[1, 2]]}],
			[{"seq": seq, "players": [], "player": "/root/Music", "static": 4, "live": {}}],
			[{"seq": seq + 1, "players": [["/root/Music", true, true]], "player": "/root/Music", "live": {"playing": true}}],
			[{"seq": seq + 2, "players": [["/root/Music", true, true]], "player": "/root/Music", "static": {"cue": 1}}]]
	for data: Array in bad_editor:
		view._seq = seq + 2
		view.receive(0, "godot_synth:music", data)
		view.receive(0, "godot_synth:session", data)
		view.receive(7, "godot_synth:music", data)
	view.controls.refresh()
	check("the view drops what it cannot read", view.target.live == before[1], str(view.target.live))
	drop(cp)


# --- sessions ------------------------------------------------------------------------------

func test_window_of() -> void:
	var w := Recorder.WINDOW
	check("an event on a window edge stays", Recorder.window_of(2.0 + 3 * w, 2.0, 4) == 3 * w)
	check("inside a window it goes to its start", is_equal_approx(Recorder.window_of(1.0 + 3.5 * w, 0.0, 4), 1.0 + 3 * w))
	check("just after a beat it goes on", is_equal_approx(Recorder.window_of(1.25 + 0.001, 0.0, 4), 1.25 + w))
	# 3/4: a beat is inside a window.
	var third := 1.0 / 3.0
	check("before a beat inside a window", Recorder.window_of(third - 0.001, 0.0, 3) == 10 * w)
	check("after a beat inside a window", Recorder.window_of(third + 0.001, 0.0, 3) == 11 * w)


func test_thinning() -> void:
	fresh()
	var cp := make(CUE)
	poll()
	var frames := 0
	while clock < 1000 + 4 * RATE:
		clock += 735   # 60 fps
		cp.set_param("heat", 0.5 + 0.4 * sin(frames * 0.1))
		cp.set_param("danger", 0.1)
		for i: int in 3:
			cp.set_state("boss")   # asked on every frame
		cp._process(0.0)
		frames += 1
		if frames % 6 == 0:
			poll()
	var last := cp.get_param("heat")
	poll()
	var session: Dictionary = Music.state().recorders[cp.get_instance_id()].session(cp)
	var events: Array = session["scenario"]["events"]
	var heat := events.filter(func(e: Dictionary) -> bool: return e.get("set_param") == "heat")
	check("a param set every frame is thinned", heat.size() <= 4 * 32 + 2 and heat.size() > 64, "%d of %d" % [heat.size(), frames])
	check("its last value stays", not heat.is_empty() and is_equal_approx(heat.back()["value"], last))
	check("a param that stays is written once", events.filter(func(e: Dictionary) -> bool: return e.get("set_param") == "danger").size() == 1)
	check("a state asked for every frame is written once per switch",
			events.filter(func(e: Dictionary) -> bool: return e.has("set_state")).size() <= 3, str(events.size()))
	drop(cp)


# Plays `bars` bars, doing what `script` says ([bar, Callable]) and polling as the editor does.
# Returns the switches and stingers of the game's log.
func play_and_watch(cp: CuePlayer, bars: float, script: Array, watch: bool = true) -> Array:
	var heard: Array = []
	var seen := [cp.conductor.get_log_dropped()]
	var frames := 0
	var next := 0
	var harvest := func() -> void:
		var log := cp.conductor.get_log()
		var dropped := cp.conductor.get_log_dropped()
		for i: int in range(maxi(0, seen[0] - dropped), log.size()):
			var entry: Dictionary = log[i]
			if entry["type"] == "switch":
				heard.append(["switch", entry["cycle"], entry["from"], entry["to"]])
			elif entry["type"] == "stinger":
				heard.append(["stinger", entry["cycle"], entry["name"]])
		seen[0] = dropped + log.size()
	while clock < 1000 + roundi(bars * RATE):
		clock += STEP
		while next < script.size() and clock >= 1000 + roundi(float(script[next][0]) * RATE):
			(script[next][1] as Callable).call()
			next += 1
		cp._process(0.0)
		harvest.call()
		frames += 1
		if watch and frames % 3 == 0:
			poll()
	return heard


# The saved file, rendered: its switches and stingers.
func rendered(path: String, source: String) -> Array:
	var scenario: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not scenario is Dictionary:
		check("the saved file is a scenario", false, path)
		return []
	var result: Dictionary = Renderer.render(source, scenario, Catalog.load_project())
	if not result["ok"]:
		check("the saved session renders", false, str(result["diagnostics"]))
		return []
	# The render counts from where the scenario starts.
	var from: Dictionary = scenario.get("from", {})
	var start := maxf(floorf(float(from.get("position", 0.0))), float(from.get("entry", 0.0)))
	var out: Array = []
	for entry: Dictionary in result["log"]:
		if entry["type"] == "switch":
			out.append(["switch", start + float(entry["cycle"]), entry["from"], entry["to"]])
		elif entry["type"] == "stinger":
			out.append(["stinger", start + float(entry["cycle"]), entry["name"]])
	return out


# Whether both have the same up to `end`, in bars: the game has scheduled a little more than
# was heard, and the render goes to the end of its last bar.
func same(a: Array, b: Array, end: float) -> bool:
	var within := func(e: Array) -> bool: return float(e[1]) < end - 0.01
	a = a.filter(within)
	b = b.filter(within)
	if a.size() != b.size():
		return false
	for i: int in a.size():
		if a[i][0] != b[i][0] or a[i].slice(2) != b[i].slice(2) or absf(float(a[i][1]) - float(b[i][1])) > 1.0e-6:
			return false
	return true


func save(name: String) -> String:
	var path := "user://live_music_%s.json" % name
	DirAccess.remove_absolute(path)
	view._asked_session = -1
	view._session = {}
	poll()
	view.save_session()
	if not view.save_to(path):
		check("the session is saved", false, view.notice.text)
	return path


func session_script(cp: CuePlayer) -> Array:
	return [
		[0.3, func() -> void: cp.set_param("heat", 0.8)],
		[2.1, func() -> void: cp.set_state("combat")],
		[3.27, func() -> void: cp.stinger("hit")],
		[5.6, func() -> void: cp.set_state("boss")],
		[6.0, func() -> void: cp.set_state("combat")],
		[6.02, func() -> void: cp.set_state("boss")],   # taken back and asked again
		[8.4, func() -> void: cp.set_state("calm")],
		[10.55, func() -> void: cp.set_param("danger", 0.9)],   # the cue's rule switches
		[15.2, func() -> void: cp.set_param("danger", 0.0)],
		[19.9, func() -> void: cp.stinger("hit")],
	]


func test_session() -> void:
	await process_frame
	fresh()
	var cp := make(CUE)
	poll()
	var live := play_and_watch(cp, 22.0, session_script(cp))
	check("the game switched and played stingers", live.size() >= 7, str(live))
	var path := save("whole")
	var scenario: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
	check("a run from its start has no from", not scenario.has("from") and scenario["duration_cycles"] >= 21.0, str(scenario.keys()))
	var again := rendered(path, CUE)
	check("replayed: the same states at the same bars", same(live, again, 22.0), "%s %s" % [live, again])
	check("the message has the command", view.notice.text.contains("tools/cue_render.gd -- \"<cue file>\" --scenario \"%s\"" % path)
			and view.notice.text.contains("loaded from text"), view.notice.text)

	cp.set_tempo(200.0)
	cp.rules_enabled = false
	run_for(cp, 1.0)
	poll()
	save("noted")
	check("what a scenario cannot say is said", view.notice.text.contains("set_tempo") and view.notice.text.contains("rules_enabled"),
			view.notice.text)
	cp.stop()
	poll()
	check("a stopped run can still be saved", Music.state().recorders[cp.get_instance_id()].session(cp).has("scenario"))
	drop(cp)


# Watched only late, after the log dropped what was first.
func test_session_late() -> void:
	fresh()
	var cp := make(CUE)
	cp.conductor.log_limit = 16
	var script: Array = []
	for i: int in 40:
		script.append([0.2 * i, func() -> void: cp.set_param("heat", 0.6 + 0.01 * (i % 7))])
	script.append([1.5, func() -> void: cp.set_state("combat")])
	play_and_watch(cp, 8.0, script, false)
	check("the log has dropped entries", cp.conductor.get_log_dropped() > 0, str(cp.conductor.get_log_dropped()))
	poll()
	var live := play_and_watch(cp, 20.0, [[9.3, func() -> void: cp.set_state("boss")],
			[10.2, func() -> void: cp.stinger("hit")], [13.7, func() -> void: cp.set_state("calm")],
			[16.1, func() -> void: cp.set_state("combat")]])
	var path := save("late")
	var scenario: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
	var from: Dictionary = scenario.get("from", {})
	check("it starts from a position", float(from.get("position", 0.0)) >= 7.0 and float(from.get("position", 0.0)) < 11.0, str(from))
	var again := rendered(path, CUE)
	var after := func(e: Array) -> bool: return float(e[1]) >= float(from.get("position", 0.0))
	check("replayed from there: the same states at the same bars", same(live.filter(after), again.filter(after), 20.0),
			"%s %s" % [live, again])
	check("the message says where it starts", view.notice.text.contains("It starts at bar ") and view.notice.text.contains("not watching"),
			view.notice.text)

	# The log drops while nobody watches: the session starts anew.
	play_and_watch(cp, 30.0, script.map(func(s: Array) -> Array: return [21.0 + s[0], s[1]]), false)
	poll()
	var recorder: Recorder = Music.state().recorders[cp.get_instance_id()]
	check("after a gap the session starts anew", recorder.checkpoints.size() == 1 and float(recorder.checkpoints[0]["at"]) > 20.0,
			str(recorder.checkpoints))
	drop(cp)


func test_session_play_from() -> void:
	fresh()
	var cp := make(CUE, "Music", false)
	cp.set("params/heat", 0.9)
	cp.play_from({"state": "boss", "bar": 6})
	cp._process(0.0)
	poll()
	var live := play_and_watch(cp, 6.0, [[1.5, func() -> void: cp.set_state("combat")], [3.6, func() -> void: cp.stinger("hit")]])
	var path := save("from")
	var from: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path)).get("from", {})
	check("a run started by play_from starts there", from.get("state") == "boss" and from.get("position") == 6.0
			and is_equal_approx(from.get("params", {}).get("heat", 0.0), 0.9), str(from))
	var again := rendered(path, CUE)
	check("replayed: play_from", same(live, again, 12.0), "%s %s" % [live, again])
	drop(cp)


# "after" rules choose between states by the visit: a session, whole or from a position, takes the
# same way.
func test_session_after() -> void:
	var source := """seed 5
tempo 240
state a:
  s("hat*4")
state b:
  s("kick*4")
state c:
  s("snare*4")
after 2: a -> b | c
after 2: b -> a | c
after 2: c -> a | b
"""
	for late: bool in [false, true]:
		fresh()
		var cp := make(source)
		if late:
			cp.conductor.log_limit = 8
			play_and_watch(cp, 13.0, [], false)
		poll()
		var live := play_and_watch(cp, 24.0 if late else 14.0, [])
		var path := save("after")
		var scenario: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
		var from: Dictionary = scenario.get("from", {})
		var since := float(from.get("position", 0.0))
		var later := func(e: Array) -> bool: return float(e[1]) >= since
		var again := rendered(path, source)
		check("after rules replay%s" % (" from a position" if late else ""), live.size() >= 5 and from.has("visit") == late
				and same(live.filter(later), again.filter(later), 24.0 if late else 14.0), "%s %s %s" % [from, live, again])
		drop(cp)
	# Started by play_from on a later visit: the session says which.
	fresh()
	var cp := make(source, "Music", false)
	cp.play_from({"state": "a", "bar": 2, "visit": 7})
	cp._process(0.0)
	poll()
	var live := play_and_watch(cp, 8.0, [])
	var path := save("after_from")
	var from: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path)).get("from", {})
	var again := rendered(path, source)
	check("after rules replay a play_from", live.size() >= 3 and from.get("visit") == 7 and same(live, again, 9.0),
			"%s %s %s" % [from, live, again])
	drop(cp)


# Longer than the renderer takes: the last part.
func test_session_long() -> void:
	fresh()
	var cp := make(CUE)
	poll()
	play_and_watch(cp, 24.0, [])
	var recorder: Recorder = Music.state().recorders[cp.get_instance_id()]
	check("positions are taken on the way", recorder.checkpoints.size() >= 3, str(recorder.checkpoints.size()))
	recorder._min_bpm = 8.0   # 370 s are then 12 bars
	var session := recorder.session(cp)
	check("a long run gives its last part", float(session["scenario"].get("from", {}).get("position", 0.0)) >= 8.0
			and session["bars"] <= 17.0 and str(session["notes"]).contains("last part"), str(session["scenario"]) + str(session["notes"]))
	drop(cp)


# --- what a player of the game would notice --------------------------------------------------

func events_of(cp: CuePlayer) -> Dictionary:
	return Music.state().recorders[cp.get_instance_id()].session(cp)


func saved(name: String) -> Dictionary:
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(save(name)))
	return data if data is Dictionary else {}


# As the game runs: commands are acted on when the frame is over, in their order.
func test_frame_end() -> void:
	fresh()
	var cp := make(CUE)
	poll()
	poll()
	Music.state().immediate = false
	view.target.set_param("heat", 0.6)
	view.target.stop()
	view._ask("play", "", 0.0)
	view.target.set_param("heat", 0.3)
	check("nothing happens in the middle of a frame", cp.is_playing() and cp.get_param("heat") < 0.2, str(cp.get_param("heat")))
	await process_frame
	check("then the commands are done, in their order", cp.is_playing() and is_equal_approx(cp.get_param("heat"), 0.3), str(cp.get_param("heat")))
	view.target.set_state("boss")
	drop(cp)
	await process_frame
	check("a player freed before the frame ended", true)
	Music.state().immediate = true


func test_heard_state() -> void:
	fresh()
	var cp := make(CUE, "Music", false)
	cp.lookahead = 0.9
	cp.play()
	cp._process(0.0)
	poll()
	run_for(cp, 0.2)
	cp.set_state("combat")
	run_for(cp, 0.3)
	poll()
	poll()
	check("the game has scheduled the switch ahead", cp.get_state() == "combat" and cp.get_heard_cycle() < 1.0,
			"%s at %f" % [cp.get_state(), cp.get_heard_cycle()])
	check("the view shows the state that is heard", view.info_label.text.contains("State: calm")
			and view.pending_label.text.begins_with("combat in "), view.info_label.text + " / " + view.pending_label.text)
	drop(cp)


func test_outro_and_pause() -> void:
	fresh()
	var cp := make(CUE)
	poll()
	cp.set_state("combat")
	run_for(cp, 3.2)
	cp.set_state("boss")   # on beat, after combat's outro of a bar
	run_for(cp, 0.5)
	poll()
	poll()
	check("the outro is shown", view.info_label.text.contains("State: combat (outro)"), view.info_label.text)
	paused = true
	poll()
	var at := view.target.get_position_cycles()
	view.target.received_usec -= 300000
	check("a paused player is told and stands", view.info_label.text.contains("Paused")
			and view.target.get_position_cycles() == at, view.info_label.text)
	paused = false
	drop(cp)


func test_drag_at_a_breakpoint() -> void:
	fresh()
	var cp := make(CUE)
	poll()
	poll()
	var slider: HSlider = view.controls.param_sliders["heat"]
	slider.drag_started.emit()
	slider.value = 0.5
	link.breaked = [0]
	poll()
	link.breaked = []
	cp.set_param("heat", 0.05)
	view._sessions[0]["sent"] = -1
	poll()
	poll()
	view.controls.refresh()
	check("a slider held at a breakpoint follows the game again", is_equal_approx(slider.value, 0.05), str(slider.value))
	drop(cp)


func test_views_and_link() -> void:
	var panel := EditorPanel.new()
	panel.recovery_dir = "user://live_music_recovery"
	root.add_child(panel)
	var one := Control.new()
	var other := Control.new()
	var first := panel.set_alternate("Timeline", one)
	var second := panel.set_alternate("Game", other)
	first.button_pressed = true
	second.button_pressed = true
	check("one view at a time", other.visible and not one.visible and not first.button_pressed)
	second.button_pressed = false
	check("and back to the text", not other.visible and not one.visible)
	panel.free()
	fresh()
	view.set_link(null)
	link.sent.clear()
	view.poll()
	check("a link that was taken away is let go", not link.music_received.is_connected(view.receive)
			and link.sent.is_empty() and status() == View.NO_GAME, status())
	view.set_link(link)


const THREE := """tempo 120
param a 0..1 = 0
param b 0..1 = 0
param c 0..1 = 0
state calm:
  note("48").s("pad").slow(2)
"""


# Three params on every frame for `seconds`, watched from play().
func write_params(cp: CuePlayer, seconds: float) -> void:
	var frame := 0
	while clock < 1000 + roundi(seconds * RATE):
		clock += 735
		cp.set_param("a", 0.5 + 0.4 * sin(frame * 0.1))
		cp.set_param("b", 0.5 + 0.4 * sin(frame * 0.13))
		cp.set_param("c", 0.5 + 0.4 * sin(frame * 0.17))
		cp._process(0.0)
		frame += 1
		if frame % 6 == 0:
			view.poll()


func test_session_every_frame() -> void:
	fresh()
	var cp := make(THREE)
	poll()
	write_params(cp, 160.0)
	var session := events_of(cp)
	check("params on every frame for 160 s keep the start", not session["scenario"].has("from") and session["bars"] >= 79.0,
			"bars %s, %d events, %s" % [session["bars"], session["events"], session["notes"]])
	var recorder: Recorder = Music.state().recorders[cp.get_instance_id()]
	check("and are kept thinned", recorder.events.size() <= 3 * 32 * 81, str(recorder.events.size()))
	drop(cp)


func test_session_full() -> void:
	fresh()
	var cp := make(THREE)
	poll()
	Music.state().recorders[cp.get_instance_id()].max_events = 1000
	write_params(cp, 60.0)
	var recorder: Recorder = Music.state().recorders[cp.get_instance_id()]
	var session := events_of(cp)
	check("what is kept is bounded", recorder.events.size() <= 1000, str(recorder.events.size()))
	check("a start that had to go is said to be gone, and why", session["scenario"].has("from")
			and str(session["notes"]).contains("too many"), str(session["notes"]))
	drop(cp)


func test_session_cue_changed() -> void:
	var other := CUE.replace("note", "n").replace("tempo 240", "tempo 240 ")
	for how: String in ["change_source", "reload_source"]:
		fresh()
		var cp := make(CUE)
		poll()
		cp.set_state("boss")
		play_and_watch(cp, 2.0, [])
		if how == "change_source":
			cp.change_source(CUE + "// another\n")
		else:
			cp.reload_source(CUE + "// another\n")
		play_and_watch(cp, 7.0, [])
		check("%s: the new cue plays" % how, cp._deck.source.ends_with("// another\n"))
		saved("changed")
		check("%s is named" % how, view.notice.text.contains("cue changed"), view.notice.text)
		drop(cp)


func test_session_seed_tempo_state() -> void:
	const BIG := 7364529176354412377
	fresh()
	var cp := make(CUE, "Music", false)
	cp.override_seed = true
	cp.seed_override = BIG
	cp.load_source(CUE)
	cp.transport.frame_source = _clock
	cp._music.mix_times_source = func() -> Vector2: return Vector2.ZERO
	cp._music.ticks_source = func() -> int: return 1_000_000 + roundi(clock * 1000000.0 / RATE)
	cp._music.latency_source = func() -> float: return 0.0
	cp.set("state", "boss")
	cp.set_tempo(200.0)
	cp.play()
	cp._process(0.0)
	poll()
	var live := play_and_watch(cp, 6.0, [[1.5, func() -> void: cp.set_state("combat")]])
	var from: Dictionary = saved("seed").get("from", {})
	check("a large seed is written as text", from.get("seed") is String and from.get("seed") == str(BIG), str(from.get("seed")))
	check("the tempo set before play()", from.get("tempo") == 200.0, str(from))
	check("the state the run started in", from.get("state") == "boss", str(from))
	var again := rendered("user://live_music_seed.json", CUE)
	check("such a session renders, the same", same(live, again, cp.get_heard_cycle()), "%s %s" % [live, again])
	drop(cp)


func render_of(path: String) -> Dictionary:
	return Renderer.render(CUE, JSON.parse_string(FileAccess.get_file_as_string(path)), Catalog.load_project())


func test_session_play_from_data() -> void:
	# A layer that only its margin holds on.
	fresh()
	var cp := make(CUE)
	cp.set_param("heat", 0.7)
	run_for(cp, 2.0)
	cp.set_param("heat", 0.45)
	run_for(cp, 1.5)
	var data := cp.get_position_data()
	check("the position has the layer", data.get("layers") == ["calm#drums"], str(data))
	cp.stop()
	cp.play_from(data)
	cp._process(0.0)
	poll()
	play_and_watch(cp, 4.0, [])
	var from: Dictionary = saved("layer").get("from", {})
	var drums: int = render_of("user://live_music_layer.json")["events"].filter(func(e: Dictionary) -> bool:
		return e.get("type") == "note" and str(e.get("track")).begins_with("calm#drums/")).size()
	check("play_from: the layers that are on are in the session", from.get("layers") == ["calm#drums"] and drums >= 4,
			"%s, %d drum notes" % [from, drums])
	drop(cp)

	# A switch that waits for a later bar than the next.
	fresh()
	cp = make(CUE, "Music", false)
	cp.play_from({"state": "boss", "position": 3.87, "to": "calm", "switch": 5.0})
	cp._process(0.0)
	poll()
	var live := play_and_watch(cp, 5.0, [])
	saved("waiting")
	var again := rendered("user://live_music_waiting.json", CUE)
	check("play_from: a waiting switch comes at its bar", live == [["switch", 5.0, "boss", "calm"]] and same(live, again, 7.0),
			"%s %s" % [live, again])
	drop(cp)


func test_session_rules_and_tape() -> void:
	fresh()
	var cp := make(CUE)
	poll()
	var live := play_and_watch(cp, 6.0, [[0.5, func() -> void: cp.set_param("danger", 0.9)]])
	var events: Array = events_of(cp)["scenario"]["events"]
	check("a rule's switch is left to the rule", live.size() == 1
			and not events.any(func(e: Dictionary) -> bool: return e.has("set_state")), "%s %s" % [live, events])
	cp.tape_stop(2.0)
	play_and_watch(cp, 6.5, [])
	saved("tape")
	check("tape_stop() is named", view.notice.text.contains("tape_stop()"), view.notice.text)
	drop(cp)


# First watched while an outro plays: the session starts after it.
func test_session_late_in_outro() -> void:
	fresh()
	var cp := make(CUE)
	cp.conductor.log_limit = 8
	var script: Array = [[0.2, func() -> void: cp.set_state("combat")]]
	for i: int in 30:
		script.append([0.3 + 0.1 * i, func() -> void: cp.set_param("heat", 0.1 + 0.001 * i)])
	script.append([3.5, func() -> void: cp.set_state("boss")])
	play_and_watch(cp, 3.9, script, false)
	poll()
	check("the first look is during an outro", cp.get_section() == "outro" and cp.conductor.get_log_dropped() > 0, cp.get_section())
	var live := play_and_watch(cp, 9.0, [[6.5, func() -> void: cp.set_state("calm")]])
	var from: Dictionary = saved("outro").get("from", {})
	check("no position is taken in an outro", from.get("state") == "boss", str(from))
	var again := rendered("user://live_music_outro.json", CUE)
	var after := func(e: Array) -> bool: return float(e[1]) >= float(from.get("position", 0.0))
	check("and the rest replays the same", same(live.filter(after), again.filter(after), 9.0), "%s %s" % [live, again])
	drop(cp)


func test_message() -> void:
	fresh()
	var cp := make(CUE)
	poll()
	poll()
	run_for(cp, 1.0)
	poll()
	var height := view.get_combined_minimum_size().y
	saved("message")
	check("the message takes no room from the controls", view.notice.get_window() != root
			and view.get_combined_minimum_size().y == height, "%f %f" % [height, view.get_combined_minimum_size().y])
	drop(cp)


# A game started with the editor's debugger option answers a poll.
func test_over_the_debugger() -> void:
	var result := "user://live_music_wire.txt"
	DirAccess.remove_absolute(result)
	var server := TCPServer.new()
	var port := 0
	for candidate: int in range(47140, 47180):
		if server.listen(candidate, "127.0.0.1") == OK:
			port = candidate
			break
	if port == 0:
		check("debugger link: a port to listen on", false)
		return
	var pid := OS.create_process(OS.get_executable_path(), ["--headless", "--audio-driver", "Dummy",
			"--path", ProjectSettings.globalize_path("res://"), "--remote-debug", "tcp://127.0.0.1:%d" % port,
			"-s", ProjectSettings.globalize_path("res://").path_join("../tests/fixtures/live_music_game.gd"), "--", result])
	var peer: StreamPeerTCP = null
	var packets := PacketPeerStream.new()
	packets.output_buffer_max_size = 1 << 23
	packets.input_buffer_max_size = 1 << 23
	var deadline := Time.get_ticks_msec() + 30000
	var next_send := 0
	var seq := 0
	var replies: Array = []
	var session: Dictionary = {}
	while Time.get_ticks_msec() < deadline and OS.is_process_running(pid) and session.is_empty():
		if peer == null and server.is_connection_available():
			peer = server.take_connection()
			packets.stream_peer = peer
		if peer != null:
			peer.poll()
			while packets.get_available_packet_count() > 0:
				var packet: Variant = packets.get_var()
				# As RemoteDebugger sends it: message, thread, data.
				if packet is Array and packet.size() == 3 and str(packet[0]).begins_with("godot_synth:"):
					if packet[0] == "godot_synth:music":
						replies.append(packet[2][0])
					else:
						session = packet[2][0]
			if Time.get_ticks_msec() >= next_send and peer.get_status() == StreamPeerTCP.STATUS_CONNECTED:
				next_send = Time.get_ticks_msec() + 200
				seq += 1
				packets.put_var(["godot_synth:music_poll", 1, [{"seq": seq, "player": "", "have": 0}]])
				if not replies.is_empty() and replies.back().get("live", {}).get("state") == "combat":
					packets.put_var(["godot_synth:music_do", 1, [{"player": "/root/Music", "do": "session"}]])
				elif not replies.is_empty():
					packets.put_var(["godot_synth:music_do", 1, [{"player": "/root/Music", "do": "state", "name": "combat"}]])
		await process_frame
	if OS.is_process_running(pid):
		OS.kill(pid)
	server.stop()
	var live: Dictionary = replies.back().get("live", {}) if not replies.is_empty() else {}
	check("debugger link: the game answers polls and takes a state", live.get("state") == "combat", "%d replies, %s" % [replies.size(), live])
	check("debugger link: the game sends the session", session.has("scenario") and str(session["scenario"]).contains("combat"), str(session))
