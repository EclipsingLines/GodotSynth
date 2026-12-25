class_name SynthStatsOverlay
extends Control
## A small panel with what the synths cost, for the screen of the device you
## test on. Add one to any scene: [code]add_child(SynthStatsOverlay.new())[/code].
##
## It shows the values of [method SynthStats.get_totals], takes no input, keeps
## running while the tree is paused and does nothing while hidden.

## The text turns to [member warning_color] while the load peak is above this
## (1 is all of the time there is).
@export_range(0.0, 1.0, 0.01, "or_greater") var warning_load: float = 0.5
## How often the numbers are read.
@export_range(0.5, 30.0, 0.5) var updates_per_second: float = 4.0
## Size of the text, before the scale of the window or canvas.
@export_range(8, 64) var font_size: int = 14:
	set(value):
		font_size = maxi(value, 1) # the range only guards the inspector
		_refit()
@export var text_color: Color = Color.WHITE:
	set(value):
		text_color = value
		queue_redraw()
@export var warning_color: Color = Color(1.0, 0.55, 0.2):
	set(value):
		warning_color = value
		queue_redraw()
@export var background_color: Color = Color(0.0, 0.0, 0.0, 0.7):
	set(value):
		background_color = value
		queue_redraw()

const _PADDING: float = 6.0

var _lines: PackedStringArray = PackedStringArray()
var _warning: bool = false
var _next_msec: int = 0
# What the text needs. Size, custom_minimum_size and anchors are the user's.
var _needed: Vector2 = Vector2.ZERO

func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	process_mode = Node.PROCESS_MODE_ALWAYS
	set_process(false)

func _notification(what: int) -> void:
	if what == NOTIFICATION_ENTER_TREE or what == NOTIFICATION_VISIBILITY_CHANGED:
		var shown: bool = is_visible_in_tree()
		set_process(shown)
		if shown:
			refresh()
	elif what == NOTIFICATION_READY:
		# Godot has just turned processing on, also for a hidden overlay.
		set_process(is_visible_in_tree())
	elif what == NOTIFICATION_EXIT_TREE:
		set_process(false)
	elif what == NOTIFICATION_THEME_CHANGED:
		_refit()

# By the clock, not by delta: Engine.time_scale must not slow it down or stop it.
func _process(_delta: float) -> void:
	if Time.get_ticks_msec() >= _next_msec:
		refresh()

## Reads the numbers now instead of at the next update.
func refresh() -> void:
	_next_msec = Time.get_ticks_msec() + int(1000.0 / maxf(updates_per_second, 0.5))
	var stats: Dictionary = SynthStats.get_totals()
	var load_now: float = stats["dsp_load"]
	var load_peak: float = stats["dsp_load_peak"]
	var lines: PackedStringArray = PackedStringArray([
		"synth load %.1f %%  peak %.1f %%" % [load_now * 100.0, load_peak * 100.0],
		"voices %d" % stats["voices"],
		"late %d  stolen %d" % [stats["late_events"], stats["stolen_notes"]],
	])
	var limit: float = SynthStats.get_load_limit()
	if limit > 0.0:
		lines.append("limit %d %%  shed %d%s" % [roundi(limit * 100.0), stats["shed_notes"],
				"  (acting)" if stats["limited_playbacks"] > 0 else ""])
	var warning: bool = load_peak > warning_load
	if lines != _lines or warning != _warning:
		_lines = lines
		_warning = warning
		_layout()

## The lines on screen.
func get_text() -> String:
	return "\n".join(_lines)

## Whether the text is shown in [member warning_color].
func is_warning() -> bool:
	return _warning

func _get_minimum_size() -> Vector2:
	return _needed

# The text got smaller or larger as a whole: measures it anew.
func _refit() -> void:
	_needed = Vector2.ZERO
	_layout()

# While the numbers change it only grows, so that it does not jitter.
func _layout() -> void:
	if _lines.is_empty():
		return
	var font: Font = get_theme_default_font()
	var width: float = 0.0
	for line: String in _lines:
		width = maxf(width, font.get_string_size(line, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x)
	var needed: Vector2 = Vector2(width, font.get_height(font_size) * _lines.size()) + Vector2.ONE * _PADDING * 2.0
	_needed = _needed.max(needed.ceil())
	update_minimum_size()
	queue_redraw()

func _draw() -> void:
	if _lines.is_empty():
		return
	var font: Font = get_theme_default_font()
	draw_rect(Rect2(Vector2.ZERO, size), background_color)
	var color: Color = warning_color if _warning else text_color
	var line_height: float = font.get_height(font_size)
	for i: int in _lines.size():
		var at: Vector2 = Vector2(_PADDING, _PADDING + font.get_ascent(font_size) + line_height * i)
		draw_string(font, at, _lines[i], HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, color)
