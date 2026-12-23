extends SceneTree
# Run by tests/export_smoke.sh with the editor binary before the export: saves the patches the
# game uses, as a user saves a configuration from the inspector.

func _initialize() -> void:
	# A plain sine, so that the game knows which pitch and level to expect.
	var sine := VASynthConfiguration.new()
	sine.waveform_modulation = ModulatedParameter.new()
	var amplitude := ModulatedParameter.new()
	amplitude.base_value = 0.0
	amplitude.mod_amount = 1.0
	amplitude.mod_type = 0
	var envelope := ADSR.new()
	envelope.attack = 0.01
	envelope.decay = 0.05
	envelope.sustain_level = 1.0
	envelope.release = 0.05
	amplitude.source = envelope
	sine.amplitude_modulation = amplitude
	sine.pitch_modulation = ModulatedParameter.new()
	sine.pulse_width_modulation = ModulatedParameter.new()
	sine.bottom_waveform = 0
	sine.middle_waveform = 0
	sine.top_waveform = 0

	# The project catalog's instrument. headroom_db marks it: no built-in preset has 7.
	var choir := VASynthConfiguration.new()
	choir.set_preset(PadSynthPreset.new())
	(choir.amplitude_modulation.source as ADSR).attack = 0.01
	choir.headroom_db = 7.0

	for entry: Array in [[sine, "res://smoke/sine.tres"], [choir, "res://smoke/choir.tres"]]:
		var error := ResourceSaver.save(entry[0], entry[1])
		if error != OK:
			print("FAIL save %s: error %d" % [entry[1], error])
			quit(1)
			return
	quit(0)
