extends Node
## Demo of [BabbleVoice]: type a line, pick who says it, and watch the text
## appear in step with the voice.

const LINE := "Hello there! Ready? Take the lantern, the cave is [b]very[/b] dark..."

var voice: BabbleVoice
var line_edit: LineEdit
var characters: OptionButton
var text_label: RichTextLabel


func _ready() -> void:
	voice = BabbleVoice.new()
	add_child(voice)

	var box := VBoxContainer.new()
	var layer := CanvasLayer.new()
	add_child(layer)
	layer.add_child(box)
	box.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT, Control.PRESET_MODE_MINSIZE, 16)

	line_edit = LineEdit.new()
	line_edit.text = LINE
	line_edit.text_submitted.connect(func(_text: String) -> void: _say())
	box.add_child(line_edit)

	var row := HBoxContainer.new()
	box.add_child(row)
	characters = OptionButton.new()
	for preset: String in BabbleCharacter.PRESET_NAMES:
		characters.add_item(preset)
	row.add_child(characters)
	for entry: Array in [["Say", _say], ["Stop", voice.stop]]:
		var button := Button.new()
		button.text = entry[0]
		button.pressed.connect(entry[1])
		row.add_child(button)

	text_label = RichTextLabel.new()
	text_label.bbcode_enabled = true
	text_label.fit_content = true
	text_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(text_label)


func _say() -> void:
	voice.character = BabbleCharacter.preset(characters.get_item_text(characters.selected))
	voice.say_into(text_label, line_edit.text)
