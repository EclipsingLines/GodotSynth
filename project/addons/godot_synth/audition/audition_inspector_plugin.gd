@tool
extends EditorInspectorPlugin
# Puts an audition strip on top of every SynthConfiguration, nested ones too.

const Audition := preload("audition_player.gd")
const Strip := preload("audition_strip.gd")

var audition: Audition


func _init(p_audition: Audition) -> void:
	audition = p_audition


func _can_handle(object: Object) -> bool:
	return object is SynthConfiguration


func _parse_begin(object: Object) -> void:
	add_custom_control(Strip.new(audition, object as SynthConfiguration, EditorInterface.get_editor_scale()))
