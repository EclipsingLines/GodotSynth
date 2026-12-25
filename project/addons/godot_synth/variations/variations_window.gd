@tool
extends Window
## The panel in a window of its own, with what needs the editor: undo and the file
## dialog.

const _Panel := preload("variations_panel.gd")
const _Apply := preload("variation_apply.gd")
const _Walk := preload("variation_walk.gd")

var panel := _Panel.new()
var sound: Resource
var _opened := "" # The sound as it was, to notice an edit made meanwhile.
var _warned := false


func _init(p_sound: Resource) -> void:
	sound = p_sound
	title = "Variations: %s" % (sound.resource_path.get_file() if not sound.resource_path.is_empty() else "unsaved sound")
	size = Vector2i(660, 640)
	wrap_controls = true
	var margin := MarginContainer.new()
	for side: String in ["left", "top", "right", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 8)
	margin.set_anchors_preset(Control.PRESET_FULL_RECT)
	margin.add_child(panel)
	add_child(margin)
	close_requested.connect(queue_free)
	window_input.connect(_on_window_input)
	panel.use_requested.connect(_use)
	panel.save_requested.connect(_save)


func _ready() -> void:
	_opened = _Apply.describe(sound)
	panel.open(sound, _Apply.refusal(sound))
	panel.buttons[4].grab_focus.call_deferred()


func _on_window_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		queue_free()


func _use(variant: Resource) -> void:
	if not _warned and _Apply.describe(sound) != _opened:
		_warned = true
		panel.status.text = "The sound was edited since this window was opened. Press \"Use\" again to replace those edits (Undo brings them back)."
		return
	var undo := EditorInterface.get_editor_undo_redo()
	undo.create_action("Use sound variation", UndoRedo.MERGE_DISABLE, sound)
	for step: Dictionary in _Apply.steps(sound, variant):
		undo.callv("add_do_method", [sound, step.method] + step.do)
		undo.callv("add_undo_method", [sound, step.method] + step.undo)
	undo.add_do_method(sound, "emit_changed")
	undo.add_undo_method(sound, "emit_changed")
	undo.add_do_method(sound, "notify_property_list_changed")
	undo.add_undo_method(sound, "notify_property_list_changed")
	undo.commit_action()
	queue_free()


func _save(variant: Resource) -> void:
	var dialog := EditorFileDialog.new()
	dialog.file_mode = EditorFileDialog.FILE_MODE_SAVE_FILE
	dialog.access = EditorFileDialog.ACCESS_RESOURCES
	dialog.filters = PackedStringArray(["*.tres"])
	dialog.title = "Save the variation"
	var from := sound.resource_path
	var own := not from.is_empty() and not "::" in from and not from.begins_with("res://addons/godot_synth/")
	var base := from.get_file().get_basename() if not from.is_empty() and not "::" in from else "sound"
	dialog.current_path = "%s/%s_variation.tres" % [from.get_base_dir() if own else "res://", base]
	dialog.file_selected.connect(_write.bind(variant))
	dialog.file_selected.connect(dialog.queue_free.unbind(1))
	dialog.canceled.connect(dialog.queue_free)
	add_child(dialog)
	dialog.popup_centered_ratio(0.6)


func _write(path: String, variant: Resource) -> void:
	if path.begins_with("res://addons/godot_synth/"):
		panel.status.text = "Nothing is written into the addon's folder. Choose a place of your own."
		return
	var out: Resource = _Walk.copy(variant)
	var error := ResourceSaver.save(out, path)
	if error != OK:
		panel.status.text = "%s cannot be saved (%s)." % [path, error_string(error)]
		return
	EditorInterface.get_resource_filesystem().update_file(path)
	panel.status.text = "Saved %s." % path
