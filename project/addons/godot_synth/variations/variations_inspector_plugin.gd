@tool
extends EditorInspectorPlugin
# "Variations..." on top of a sound or a sound-effect recipe.

const _Window := preload("variations_window.gd")

var _window: _Window


func _can_handle(object: Object) -> bool:
	return object is SynthConfiguration and (object as SynthConfiguration).create_engine() != null \
			or object is SynthSfxRecipe


func _parse_begin(object: Object) -> void:
	var button := Button.new()
	button.text = "Variations..."
	button.tooltip_text = "Hear eight relatives of this sound, and keep the one you like."
	button.pressed.connect(open.bind(object as Resource))
	add_custom_control(button)


func open(sound: Resource) -> void:
	close()
	_window = _Window.new(sound)
	EditorInterface.popup_dialog_centered(_window, _window.size)


func close() -> void:
	if is_instance_valid(_window):
		_window.queue_free()
	_window = null
