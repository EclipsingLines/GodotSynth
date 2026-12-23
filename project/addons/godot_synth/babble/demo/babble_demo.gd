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

	var layer := CanvasLayer.new()
	add_child(layer)
	var margin := MarginContainer.new()
	margin.set_anchors_preset(Control.PRESET_FULL_RECT)
	for side: String in ["left", "top", "right", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 16)
	layer.add_child(margin)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	margin.add_child(box)

	var title := Label.new()
	title.text = "GodotSynth babble demo"
	box.add_child(title)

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
	var say := Button.new()
	say.text = "Say"
	say.pressed.connect(_say)
	row.add_child(say)
	var stop := Button.new()
	stop.text = "Stop"
	stop.pressed.connect(voice.stop)
	row.add_child(stop)

	text_label = RichTextLabel.new()
	text_label.bbcode_enabled = true
	text_label.fit_content = true
	text_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(text_label)


func _say() -> void:
	voice.character = BabbleCharacter.preset(characters.get_item_text(characters.selected))
	voice.say_into(text_label, line_edit.text)
