@tool
extends EditorInspectorPlugin
## On top of an SfxRecipe in the inspector: what is wrong with it, and a button
## that plays one shot.


func _can_handle(object: Object) -> bool:
	return object is SfxRecipe


func _parse_begin(object: Object) -> void:
	var recipe := object as SfxRecipe
	var box := VBoxContainer.new()
	var warning := Label.new()
	warning.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	warning.add_theme_color_override("font_color", Color(1.0, 0.75, 0.3))
	var player := AudioStreamPlayer.new()
	var button := Button.new()
	button.text = "Play a shot"
	var show_problems := func() -> void:
		warning.text = "\n".join(recipe.get_problems())
		warning.visible = not warning.text.is_empty()
	button.pressed.connect(func() -> void:
		show_problems.call()
		player.stream = recipe.bake(randi(), true)
		if player.stream != null:
			player.play())
	show_problems.call()
	box.add_child(warning)
	box.add_child(button)
	box.add_child(player)
	add_custom_control(box)
