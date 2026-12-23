extends Node
## Demo of the music's time for a game: a square pulses on the beat, the notes of the silent
## "marker" instrument fall towards a line, Space (or the Hit button) says how many milliseconds
## the press was off the nearest eighth, and a slider calibrates.

const CUE_PATH := "res://addons/godot_synth/cue/demo/music_clock.cue"
const PlayerScript = preload("res://addons/godot_synth/cue/cue_player.gd")
## How many cycles (bars) a note is visible before it reaches the line.
const FALL_CYCLES := 1.0
const LANE_SIZE := Vector2(120, 300)
const LINE_Y := 270.0

var player: PlayerScript
var pulse: ColorRect
var lane: Control
var line: ColorRect
var band_bars: Array[ColorRect] = []
var position_label: Label
var judge_label: Label
var offset_label: Label
var upcoming: Array[Dictionary] = []   # of get_upcoming_notes("marker")
var falling: Array[ColorRect] = []
var _flash: float = 0.0
var _line_flash: float = 0.0

func _ready() -> void:
	player = PlayerScript.new()
	player.name = "CuePlayer"
	add_child(player)
	player.meter_enabled = true
	var diagnostics: Array[Dictionary] = player.load_cue(CUE_PATH)
	_build_ui()
	if not player.is_loaded():
		position_label.text = "\n".join(diagnostics.map(func(d: Dictionary) -> String: return d["message"]))
		return
	player.beat.connect(_on_beat)
	player.note_played.connect(_on_note_played)
	player.upcoming_notes_changed.connect(_refresh_upcoming)
	player.play()

func _build_ui() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	var box := VBoxContainer.new()
	box.position = Vector2(16, 16)
	box.add_theme_constant_override("separation", 8)
	layer.add_child(box)

	var title := Label.new()
	title.text = "GodotSynth music clock demo: press Space on the eighths"
	box.add_child(title)
	position_label = Label.new()
	box.add_child(position_label)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 24)
	box.add_child(row)
	var holder := Control.new()
	holder.custom_minimum_size = Vector2(96, 96)
	row.add_child(holder)
	pulse = ColorRect.new()
	pulse.size = Vector2(80, 80)
	pulse.position = Vector2(8, 8)
	pulse.pivot_offset = pulse.size / 2.0
	holder.add_child(pulse)
	lane = Control.new()
	lane.custom_minimum_size = LANE_SIZE
	lane.clip_contents = true
	row.add_child(lane)
	var back := ColorRect.new()
	back.color = Color(0.12, 0.12, 0.16)
	back.size = LANE_SIZE
	lane.add_child(back)
	# Low, mid and high level of the music.
	var meters := Control.new()
	meters.custom_minimum_size = Vector2(72, LANE_SIZE.y)
	row.add_child(meters)
	for i in 3:
		var bar := ColorRect.new()
		bar.color = Color(0.4, 0.85, 0.5)
		bar.position = Vector2(i * 26, LANE_SIZE.y)
		meters.add_child(bar)
		band_bars.append(bar)
	line = ColorRect.new()
	line.position = Vector2(0, LINE_Y)
	line.size = Vector2(LANE_SIZE.x, 4)
	lane.add_child(line)

	judge_label = Label.new()
	judge_label.text = "Press Space"
	box.add_child(judge_label)

	var buttons := HBoxContainer.new()
	box.add_child(buttons)
	var hit := Button.new()
	hit.text = "Hit"
	hit.button_down.connect(_hit)
	hit.focus_mode = Control.FOCUS_NONE
	buttons.add_child(hit)
	for state_name: String in ["easy", "hard"]:
		var b := Button.new()
		b.text = "State: " + state_name
		b.focus_mode = Control.FOCUS_NONE
		b.pressed.connect(func() -> void: player.set_state(state_name))
		buttons.add_child(b)

	offset_label = Label.new()
	box.add_child(offset_label)
	var slider := HSlider.new()
	slider.min_value = -200.0
	slider.max_value = 300.0
	slider.step = 1.0
	slider.custom_minimum_size = Vector2(360, 24)
	slider.focus_mode = Control.FOCUS_NONE
	slider.value_changed.connect(_on_offset_changed)
	box.add_child(slider)
	_on_offset_changed(slider.value)

func _input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key != null and key.pressed and not key.echo and key.keycode == KEY_SPACE:
		_hit()

func _hit() -> void:
	var off := player.judge("beat/2", Time.get_ticks_usec())
	if is_inf(off):
		judge_label.text = "The music is not playing"
		return
	judge_label.text = "%+.0f ms (%s)" % [off, "good" if absf(off) <= 50.0 else ("early" if off < 0.0 else "late")]

func _on_offset_changed(value: float) -> void:
	player.calibration_offset_ms = value
	offset_label.text = "Calibration: %+.0f ms (raise it if your presses read late)" % value

func _on_beat(_bar_index: int, beat_in_bar: int) -> void:
	_flash = 1.0 if beat_in_bar == 0 else 0.6
	_refresh_upcoming()   # the notes come into view as the music moves on

func _on_note_played(instrument: String, _note: int, _velocity: float) -> void:
	if instrument == "marker":
		_line_flash = 1.0

func _refresh_upcoming() -> void:
	# A beat further than the lane is high, so that a note is there before it scrolls in.
	upcoming.assign(player.get_upcoming_notes("marker", FALL_CYCLES + 0.25)["notes"])

func _process(delta: float) -> void:
	if player == null or not player.is_loaded():
		return
	_flash = maxf(0.0, _flash - delta * 4.0)
	_line_flash = maxf(0.0, _line_flash - delta * 6.0)
	pulse.color = Color(0.2, 0.25, 0.35).lerp(Color(1.0, 0.8, 0.2), _flash)
	pulse.scale = Vector2.ONE * (1.0 + 0.2 * _flash)
	line.color = Color(0.5, 0.5, 0.6).lerp(Color.WHITE, _line_flash)
	for i in band_bars.size():
		var height := LANE_SIZE.y * minf(1.0, 2.0 * player.get_band_level(i as AudioSynthPlayer.MeterBand))
		band_bars[i].position.y = LANE_SIZE.y - height
		band_bars[i].size = Vector2(20, height)
	var now := player.get_heard_cycle()
	position_label.text = "%s  bar %d  beat %.2f" % [player.get_state(), int(now), fposmod(now, 1.0) * 4.0 + 1.0]
	var used := 0
	for note: Dictionary in upcoming:
		var away: float = float(note["cycle"]) - now
		if away < 0.0 or away > FALL_CYCLES:
			continue
		if used == falling.size():
			var rect := ColorRect.new()
			rect.color = Color(0.3, 0.75, 1.0)
			rect.size = Vector2(80, 10)
			lane.add_child(rect)
			falling.append(rect)
		falling[used].position = Vector2(20, LINE_Y * (1.0 - away / FALL_CYCLES) - 3.0)
		falling[used].visible = true
		used += 1
	for i in range(used, falling.size()):
		falling[i].visible = false
