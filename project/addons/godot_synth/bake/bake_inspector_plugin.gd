@tool
extends EditorInspectorPlugin
# The strip on top of a SynthBake, and "Bake to WAV..." on top of a sound.

const Bake := preload("res://addons/godot_synth/bake/synth_bake.gd")
const Strip := preload("res://addons/godot_synth/bake/bake_strip.gd")
const _ADDON := "res://addons/godot_synth/"


func _can_handle(object: Object) -> bool:
	return object is Bake or object is SynthConfiguration or object is SynthSfxRecipe


func _parse_begin(object: Object) -> void:
	if object is Bake:
		add_custom_control(Strip.new(object as Bake))
		return
	var button := Button.new()
	button.text = "Bake to WAV..."
	button.tooltip_text = "Make (or open) the SynthBake that writes this sound to WAV files."
	button.pressed.connect(open_bake.bind(object as Resource))
	add_custom_control(button)


# Where the SynthBake of a sound belongs, or "" if the sound has no place of its own to
# put it beside: built into another file, or one of the addon's.
static func bake_path_of(sound: Resource) -> String:
	var path := sound.resource_path
	if path.is_empty() or "::" in path or path.begins_with(_ADDON):
		return ""
	return path.get_basename() + "_bake.tres"


# The SynthBake at path for this sound, made and saved if there is none. Returns it, or
# the reason as a String.
static func bake_for(sound: Resource, path: String) -> Variant:
	if path.begins_with(_ADDON):
		return "Nothing is written into the addon's folder. Choose a place under res:// of your own."
	if FileAccess.file_exists(path):
		var there := load(path) as Bake
		if there == null or there.source != sound:
			return "%s exists and is not the bake of this sound." % path
		return there
	var bake := Bake.new()
	bake.source = sound
	var error := ResourceSaver.save(bake, path)
	if error != OK:
		return "%s cannot be saved (%s)." % [path, error_string(error)]
	bake.take_over_path(path)
	return bake


func open_bake(sound: Resource) -> void:
	var path := bake_path_of(sound)
	if not path.is_empty():
		_show(bake_for(sound, path), path)
		return
	var dialog := EditorFileDialog.new()
	dialog.file_mode = EditorFileDialog.FILE_MODE_SAVE_FILE
	dialog.access = EditorFileDialog.ACCESS_RESOURCES
	dialog.filters = PackedStringArray(["*.tres"])
	var built_in := sound.resource_path.is_empty() or "::" in sound.resource_path
	dialog.title = "Save the bake (it holds a copy of this built-in sound)" if built_in else "Save the bake"
	var name := sound.resource_path.get_file().get_basename() if not built_in else "sound"
	dialog.current_path = "res://%s_bake.tres" % name
	dialog.file_selected.connect(func(chosen: String) -> void:
		_show(bake_for(sound, chosen), chosen)
		dialog.queue_free())
	dialog.canceled.connect(dialog.queue_free)
	EditorInterface.popup_dialog_centered_ratio(dialog, 0.5)


func _show(result: Variant, path: String) -> void:
	if result is String:
		var alert := AcceptDialog.new()
		alert.dialog_text = result
		alert.confirmed.connect(alert.queue_free)
		alert.canceled.connect(alert.queue_free)
		EditorInterface.popup_dialog_centered(alert)
		return
	EditorInterface.get_resource_filesystem().update_file(path)
	EditorInterface.edit_resource(result as Resource)
