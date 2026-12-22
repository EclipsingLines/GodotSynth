@tool
@icon("res://addons/godot_synth/icons/synth_config.svg")
class_name CueFile
extends Resource
## A .cue file as a resource: the source text and nothing else.
##
## Compiled patterns hold Callables and diagnostics depend on the instrument
## catalog, so neither is stored here. CuePlayer builds both at load time.
## The inspector shows the text read-only: edit the .cue file itself.

## The text of the .cue file.
@export_custom(PROPERTY_HINT_MULTILINE_TEXT, "", PROPERTY_USAGE_DEFAULT | PROPERTY_USAGE_READ_ONLY)
var source: String = ""
