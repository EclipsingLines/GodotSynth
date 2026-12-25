class_name SynthMonitors
extends RefCounted
## Graphs of what the synths cost in the editor's Debugger > Monitors, category
## Synth. Call [code]SynthMonitors.add()[/code] once while the game runs.
##
## The values are those of [method SynthStats.get_totals].

const DSP_LOAD: StringName = &"Synth/DSP load %"
const VOICES: StringName = &"Synth/Voices"
const STOLEN_NOTES: StringName = &"Synth/Stolen notes"
const LATE_EVENTS: StringName = &"Synth/Late events"
const CLIPPED_SAMPLES: StringName = &"Synth/Clipped samples"
const SHED_NOTES: StringName = &"Synth/Shed notes"
const LIMITED_SYNTHS: StringName = &"Synth/Limited synths"

const _KEYS: Dictionary[StringName, String] = {
	DSP_LOAD: "dsp_load",
	VOICES: "voices",
	STOLEN_NOTES: "stolen_notes",
	LATE_EVENTS: "late_events",
	CLIPPED_SAMPLES: "clipped_samples",
	SHED_NOTES: "shed_notes",
	LIMITED_SYNTHS: "limited_playbacks",
}

## Adds the monitors. Those that are there already stay.
static func add() -> void:
	for id: StringName in _KEYS:
		if not Performance.has_custom_monitor(id):
			Performance.add_custom_monitor(id, _value, [id])

## Takes the monitors away again. Does nothing when there are none.
static func remove() -> void:
	for id: StringName in _KEYS:
		if Performance.has_custom_monitor(id):
			Performance.remove_custom_monitor(id)

static func _value(id: StringName) -> float:
	var value: float = SynthStats.get_totals()[_KEYS[id]]
	return value * 100.0 if id == DSP_LOAD else value
