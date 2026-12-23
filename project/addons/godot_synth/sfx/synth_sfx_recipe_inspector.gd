@tool
extends EditorInspectorPlugin
## On top of an SynthSfxRecipe in the inspector: what is wrong with it, and a button
## that plays one shot.


func _can_handle(object: Object) -> bool:
	return object is SynthSfxRecipe


func _parse_begin(object: Object) -> void:
	add_custom_control(make_strip(object as SynthSfxRecipe))


## The warning and the button for one recipe. A function of its own, so that it
## can be tried outside the editor.
static func make_strip(recipe: SynthSfxRecipe) -> VBoxContainer:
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
	# Also after an edit or an undo, for as long as this strip is shown.
	recipe.changed.connect(show_problems)
	box.tree_exiting.connect(func() -> void:
		if recipe.changed.is_connected(show_problems):
			recipe.changed.disconnect(show_problems))
	box.add_child(warning)
	box.add_child(button)
	box.add_child(player)
	return box
