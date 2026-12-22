@tool
extends Control
# The drawn keys. Plays with the mouse (press, drag across, release) and, only
# while it has keyboard focus, with the computer keyboard.

const Keys := preload("audition_keys.gd")
const Audition := preload("audition_player.gd")

const MOUSE_SOURCE := "mouse"
const KEY_PREFIX := "key:"
# Sizes in pixels at 100% editor scale.
const HEIGHT := 60.0
const MIN_WIDTH := 150.0

var audition: Audition
var config: SynthConfiguration
var ui_scale := 1.0

var _mouse_down := false


func _init(p_audition: Audition, p_config: SynthConfiguration, p_scale: float) -> void:
	audition = p_audition
	config = p_config
	ui_scale = p_scale
	custom_minimum_size = Vector2(MIN_WIDTH, HEIGHT) * ui_scale
	focus_mode = Control.FOCUS_ALL


func _gui_input(event: InputEvent) -> void:
	var button := event as InputEventMouseButton
	var motion := event as InputEventMouseMotion
	var key := event as InputEventKey
	if button and button.button_index == MOUSE_BUTTON_LEFT:
		if button.pressed:
			grab_focus()
			_mouse_down = true
			_play_at(button.position)
		else:
			release_mouse()
		accept_event()
	elif motion and _mouse_down:
		# The release can go missing, for example behind a popup.
		if motion.button_mask & MOUSE_BUTTON_MASK_LEFT:
			_play_at(motion.position)
		else:
			release_mouse()
		accept_event()
	elif key:
		if handle_key(key):
			accept_event()


# True when the key belongs to the strip. Every other key is left to the editor.
func handle_key(event: InputEventKey) -> bool:
	var code := event.physical_keycode
	var source := KEY_PREFIX + str(code)
	var plays := Keys.COMPUTER_KEYS.has(code)
	var octave := 0
	if code == Keys.OCTAVE_DOWN_KEY:
		octave = -1
	elif code == Keys.OCTAVE_UP_KEY:
		octave = 1
	if not plays and octave == 0:
		return false
	if not event.pressed:
		# Also with a modifier down by now: the note must not stick.
		audition.note_off(source)
		return true
	if event.ctrl_pressed or event.alt_pressed or event.meta_pressed or event.shift_pressed:
		return false
	if not event.echo:
		if plays:
			audition.activate(config)
			audition.note_on(source, Keys.note_for_key(code, audition.base_note), audition.velocity)
		else:
			audition.shift_octave(octave)
	return true


func release_mouse() -> void:
	_mouse_down = false
	audition.note_off(MOUSE_SOURCE)


func release_all_input() -> void:
	release_mouse()
	audition.release_sources(KEY_PREFIX)


func _play_at(pos: Vector2) -> void:
	var offset := Keys.offset_at(pos, size)
	var note := audition.base_note + offset if offset >= 0 else -1
	audition.activate(config)
	if note == _mouse_note():
		return
	audition.note_off(MOUSE_SOURCE)
	if note >= 0:
		audition.note_on(MOUSE_SOURCE, note, audition.velocity)


func _mouse_note() -> int:
	return audition.held_note(MOUSE_SOURCE)


func _notification(what: int) -> void:
	if not is_instance_valid(audition):
		return
	match what:
		NOTIFICATION_FOCUS_ENTER:
			queue_redraw()
		NOTIFICATION_FOCUS_EXIT:
			audition.release_sources(KEY_PREFIX)
			queue_redraw()
		NOTIFICATION_WM_WINDOW_FOCUS_OUT, NOTIFICATION_APPLICATION_FOCUS_OUT:
			release_all_input()
		NOTIFICATION_VISIBILITY_CHANGED:
			if not is_visible_in_tree():
				release_all_input()
		NOTIFICATION_EXIT_TREE:
			release_all_input()


func _theme_color(name: String, fallback: Color) -> Color:
	return get_theme_color(name, "Editor") if has_theme_color(name, "Editor") else fallback


func _draw() -> void:
	# A strip the plugin is removing can still be drawn once.
	if not is_instance_valid(audition):
		return
	var accent := _theme_color("accent_color", Color(0.44, 0.73, 0.98))
	var outline := _theme_color("dark_color_3", Color(0.1, 0.1, 0.1))
	var white := Color(0.88, 0.88, 0.88)
	var black := Color(0.16, 0.16, 0.18)
	var lit: Array[int] = []
	if audition.get_configuration() == config:
		lit = audition.lit_notes()
	var font := get_theme_default_font()
	var font_size := int(9.0 * ui_scale)
	var letters := {}
	if has_focus():
		for code: int in Keys.COMPUTER_KEYS:
			var keycode := DisplayServer.keyboard_get_label_from_physical(code) if DisplayServer.get_name() != "headless" else code
			letters[Keys.COMPUTER_KEYS[code]] = OS.get_keycode_string(keycode)

	for black_pass in [false, true]:
		for offset in Keys.KEY_COUNT:
			if Keys.is_black(offset) != black_pass:
				continue
			var rect := Keys.key_rect(offset, size)
			var note := audition.base_note + offset
			var color := black if black_pass else white
			if note in lit:
				color = accent
			draw_rect(rect, color)
			draw_rect(rect, outline, false, maxf(1.0, ui_scale))
			var text_color := Color.WHITE if black_pass and not note in lit else Color(0.1, 0.1, 0.1)
			if letters.has(offset):
				var letter: String = letters[offset]
				_draw_label(font, font_size, rect, rect.size.y - (3.0 if black_pass else 13.0) * ui_scale, letter, text_color)
			if posmod(offset, 12) == 0:
				_draw_label(font, font_size, rect, rect.size.y - 3.0 * ui_scale, Keys.note_name(note), text_color)

	if has_focus():
		draw_rect(Rect2(Vector2.ZERO, size).grow(-ui_scale), accent, false, 2.0 * ui_scale)


# Centred in the key, and left out when the key is too narrow for it.
func _draw_label(font: Font, font_size: int, rect: Rect2, baseline: float, text: String, color: Color) -> void:
	var width := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
	if width <= rect.size.x:
		draw_string(font, Vector2(rect.position.x + (rect.size.x - width) / 2.0, baseline), text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, color)
