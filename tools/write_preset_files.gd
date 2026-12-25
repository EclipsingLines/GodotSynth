@tool
extends EditorPlugin
# Writes the preset files under addons/godot_synth/presets from the preset classes.
# Run through tools/write_preset_files.sh, which enables this as a plugin in a copy
# of the project: only a save inside the editor keeps the uid= of a resource.

const ROOT := "res://addons/godot_synth/presets"

# class: [folder, suggested note, headroom_db, tags]. A preset class that is new goes here.
# headroom_db turns a sound down to the common level (tests/test_preset_files.gd prints
# what it measures); a file that exists keeps its own.
const PRESETS := {
	"UIAcceptPreset": ["ui", 60, 2.0, ["ui", "accept"]],
	"UIConfirmPreset": ["ui", 60, 2.1, ["ui", "confirm"]],
	"UIDeclinePreset": ["ui", 60, 2.0, ["ui", "decline"]],
	"UIErrorPreset": ["ui", 60, 0.0, ["ui", "error"]],
	"UIHoverPreset": ["ui", 60, 1.1, ["ui", "hover"]],
	"UINotificationPreset": ["ui", 60, 1.8, ["ui", "notification"]],
	"ExplosionPreset": ["sfx", 60, 1.2, ["sfx", "explosion", "noisy"]],
	"FootstepPreset": ["sfx", 60, 2.3, ["sfx", "footstep", "short"]],
	"GunShotPreset": ["sfx", 60, 1.7, ["sfx", "gun", "noisy"]],
	"LaserBeamPreset": ["sfx", 60, 0.0, ["sfx", "laser"]],
	"WaterDropPreset": ["sfx", 60, 2.5, ["sfx", "water", "short"]],
	"WindPreset": ["sfx", 60, 0.0, ["sfx", "wind", "ambient", "sustained"]],
	"HiHatPreset": ["drums", 84, 2.7, ["drums", "hat", "noisy"]],
	"KickDrumPreset": ["drums", 36, 5.4, ["drums", "kick", "low"]],
	"SnareDrumPreset": ["drums", 48, 6.2, ["drums", "snare", "noisy"]],
	"SynthKickDeepPreset": ["drums", 36, 6.8, ["drums", "kick", "low"]],
	"SynthKickPunchPreset": ["drums", 36, 7.5, ["drums", "kick", "punchy"]],
	"SynthSnareTightPreset": ["drums", 48, 5.4, ["drums", "snare", "noisy"]],
	"SynthClosedHatPreset": ["drums", 60, 1.1, ["drums", "hat", "short"]],
	"SynthOpenHatPreset": ["drums", 60, 5.0, ["drums", "hat", "noisy"]],
	"SynthClapPreset": ["drums", 60, 7.8, ["drums", "clap", "noisy"]],
	"SynthTomPreset": ["drums", 45, 6.9, ["drums", "tom", "low"]],
	"SynthRimshotPreset": ["drums", 60, 6.6, ["drums", "rim", "short"]],
	"SynthCowbellPreset": ["drums", 60, 5.0, ["drums", "cowbell", "metal"]],
	"SynthCymbalPreset": ["drums", 60, 7.5, ["drums", "cymbal", "metal"]],
	"SynthChoirAahPreset": ["voice", 60, 5.5, ["voice", "choir", "sustained"]],
	"SynthChoirOohPreset": ["voice", 60, 3.8, ["voice", "choir", "sustained"]],
	"SynthMonsterRoarPreset": ["voice", 40, 4.8, ["voice", "monster", "roar"]],
	"SynthCreatureGrowlPreset": ["voice", 38, 4.1, ["voice", "creature", "growl", "sustained"]],
	"SynthGhostOohPreset": ["voice", 64, 1.5, ["voice", "ghost", "sustained"]],
	"SynthRobotVoicePreset": ["voice", 48, 6.7, ["voice", "robot", "sustained"]],
	"SynthCritterChirpPreset": ["voice", 81, 0.0, ["voice", "creature", "short"]],
	"ArpeggiatorPreset": ["synth", 72, 2.0, ["synth", "arp", "plucky"]],
	"BassPreset": ["synth", 36, 2.8, ["synth", "bass", "sustained"]],
	"LeadSynthPreset": ["synth", 72, 9.5, ["synth", "lead", "sustained"]],
	"PadSynthPreset": ["synth", 60, 0.5, ["synth", "pad", "sustained", "slow"]],
	"BellPreset": ["struck", 72, 8.5, ["struck", "bell", "ringing"]],
	"GlassPreset": ["struck", 72, 7.2, ["struck", "glass", "ringing"]],
	"HarpPreset": ["struck", 60, 4.8, ["struck", "harp", "plucked"]],
	"MarimbaPreset": ["struck", 60, 6.1, ["struck", "marimba", "mallet"]],
	"NylonStringPreset": ["struck", 52, 9.1, ["struck", "guitar", "plucked"]],
}


# Layered sounds have no preset class: they are put together here.
# name: [folder, suggested note, headroom_db, tags].
const LAYERED := {
	"click_kick": ["drums", 36, 10.2, ["drums", "kick", "low", "layered"]],
	"sub_pad": ["synth", 60, 3.4, ["synth", "pad", "sustained", "slow", "layered"]],
	"bell_string": ["struck", 60, 9.2, ["struck", "bell", "plucked", "layered"]],
}

# The drum kit, put together from the drum files written above.
# name: [folder, suggested note, headroom_db, tags]. The headroom is the kick's,
# so that the kick is as loud as alone.
const KITS := {
	"drum_kit": ["drums", 36, 7.5, ["drums", "kit", "layered"]],
}
# [key, file, level against the kick in dB, pan, choke group, note to play]
const KIT_PIECES := [
	[36, "kick_punch", 0.0, 0.5, 0, -1],
	[37, "rimshot", -5.0, 0.44, 0, -1],
	[38, "snare_tight", -1.0, 0.5, 0, -1],
	[39, "clap", -3.0, 0.56, 0, -1],
	[42, "closed_hat", -7.0, 0.62, 1, -1],
	[45, "tom", -3.0, 0.36, 0, 41],
	[46, "open_hat", -7.0, 0.62, 1, -1],
	[47, "tom", -3.0, 0.5, 0, 45],
	[49, "cymbal", -6.0, 0.34, 0, -1],
	[50, "tom", -3.0, 0.64, 0, 50],
	[56, "cowbell", -7.0, 0.68, 0, -1],
]

# An oscillator into a SynthStringResonator, put together here too.
# name: [folder, suggested note, headroom_db, tags].
const STRINGS := {
	"plucked_string": ["synth", 52, 0.0, ["synth", "plucked", "string"]],
	"mallet": ["struck", 60, 1.5, ["struck", "mallet"]],
	"bowed_string": ["synth", 60, 16.9, ["synth", "string", "bowed", "sustained"]],
}

# Oscillator B (sync, ring, phase modulation) and the noise colours.
# name: [folder, suggested note, headroom_db, tags].
const TWO_OSCILLATORS := {
	"sync_lead": ["synth", 60, 9.2, ["synth", "lead", "sync", "sustained"]],
	"fm_bell": ["struck", 72, 4.0, ["struck", "bell", "fm", "ringing"]],
	"metal_hit": ["struck", 60, 8.1, ["struck", "metal", "hit"]],
	"engine_rumble": ["sfx", 33, 0.0, ["sfx", "engine", "sustained", "noisy"]],
}


func _enter_tree() -> void:
	_run.call_deferred()


func _run() -> void:
	var fs := EditorInterface.get_resource_filesystem()
	await get_tree().process_frame
	while fs.is_scanning():
		await get_tree().process_frame
	var failed := 0
	for type: String in PRESETS:
		failed += 0 if _write(type) else 1
	for name: String in LAYERED:
		failed += 0 if _write_layered(name) else 1
	for name: String in STRINGS:
		failed += 0 if _save(_string(name), name, STRINGS[name]) else 1
	for name: String in TWO_OSCILLATORS:
		failed += 0 if _save(_two_oscillators(name), name, TWO_OSCILLATORS[name]) else 1
	for name: String in KITS:
		failed += 0 if _write_kit(name) else 1
	print("PRESETS WRITTEN" if failed == 0 else "PRESETS FAILED: %d" % failed)
	get_tree().quit(1 if failed > 0 else 0)


func _from_preset(type: String) -> SynthConfiguration:
	var config: SynthConfiguration
	if ClassDB.is_parent_class(type, "SynthDrumPreset"):
		config = SynthDrumConfiguration.new()
	elif ClassDB.is_parent_class(type, "SynthFormantPreset"):
		config = SynthFormantConfiguration.new()
	elif ClassDB.is_parent_class(type, "ResonatorSynthPreset"):
		config = ResonatorSynthConfiguration.new()
	else:
		config = VASynthConfiguration.new()
	config.set("preset", ClassDB.instantiate(type))
	return config


func _enveloped(wave: int, attack: float, decay: float, sustain: float, release: float, level: float) -> VASynthConfiguration:
	var envelope := ADSR.new()
	envelope.attack = attack
	envelope.decay = decay
	envelope.sustain_level = sustain
	envelope.release = release
	var amplitude := ModulatedParameter.new()
	amplitude.mod_max = level
	amplitude.mod_amount = 1.0
	amplitude.mod_type = 2 # Absolute
	amplitude.source = envelope
	var config := VASynthConfiguration.new()
	config.bottom_waveform = wave
	config.middle_waveform = wave
	config.top_waveform = wave
	var shape := ModulatedParameter.new()
	shape.base_value = 0.5
	config.waveform_modulation = shape
	config.amplitude_modulation = amplitude
	var pitch := ModulatedParameter.new()
	pitch.mod_min = -48.0
	pitch.mod_max = 48.0
	config.pitch_modulation = pitch
	var width := ModulatedParameter.new()
	width.base_value = 0.5
	config.pulse_width_modulation = width
	return config


# A low-pass, then the string. A struck sound has a fixed cutoff: a burst of fixed
# length fills more periods of a high note, and the filter evens that out.
func _through_string(config: VASynthConfiguration, cutoff: float, tracking: float, settings: Dictionary) -> VASynthConfiguration:
	var low := LowPassFilter.new()
	var frequency := ModulatedParameter.new()
	frequency.mod_min = 20.0
	frequency.mod_max = 20000.0
	frequency.base_value = cutoff
	low.cutoff_parameter = frequency
	low.cutoff_base_value = cutoff
	low.key_tracking = tracking
	var string := SynthStringResonator.new()
	for key: String in settings:
		string.set(key, settings[key])
	var effects := EffectChain.new()
	effects.add_effect(low)
	effects.add_effect(string)
	config.effect_chain = effects
	return config


func _string(name: String) -> VASynthConfiguration:
	match name:
		"plucked_string":
			# A short burst of noise is the pluck.
			return _through_string(_enveloped(7, 0.0005, 0.002, 0.0, 0.03, 1.0), 1800.0, 0.0,
					{"decay": 3.0, "damping": 0.3, "position": 0.18})
		"mallet":
			# A soft knock on a short, dark bar.
			return _through_string(_enveloped(2, 0.0005, 0.002, 0.0, 0.02, 0.5), 700.0, 0.0,
					{"decay": 0.9, "damping": 0.55, "position": 0.5})
		_:
			# A held saw with a little vibrato, which the string follows.
			var config := _enveloped(3, 0.15, 0.2, 0.8, 0.25, 0.12)
			var vibrato := LFO.new()
			vibrato.rate = 5.2
			config.pitch_modulation.source = vibrato
			config.pitch_modulation.mod_amount = 0.12
			return _through_string(config, 2000.0, 1.0, {"decay": 0.8, "damping": 0.45, "position": 0.12, "mix": 0.9})


func _parameter(base: float, low: float, high: float, source: ModulationSource = null, amount := 0.0) -> ModulatedParameter:
	var parameter := ModulatedParameter.new()
	parameter.mod_min = low
	parameter.mod_max = high
	parameter.base_value = base
	parameter.source = source
	parameter.mod_amount = amount
	return parameter


func _envelope(attack: float, decay: float, sustain: float, release: float) -> ADSR:
	var envelope := ADSR.new()
	envelope.attack = attack
	envelope.decay = decay
	envelope.sustain_level = sustain
	envelope.release = release
	return envelope


func _low_passed(config: VASynthConfiguration, cutoff: float, tracking: float) -> VASynthConfiguration:
	var low := LowPassFilter.new()
	low.cutoff_parameter = _parameter(cutoff, 20.0, 20000.0)
	low.cutoff_base_value = cutoff
	low.key_tracking = tracking
	var effects := EffectChain.new()
	effects.add_effect(low)
	config.effect_chain = effects
	return config


func _two_oscillators(name: String) -> VASynthConfiguration:
	match name:
		"sync_lead":
			# B alone, synced to A: its pitch falls onto the tone of the note.
			var config := _enveloped(3, 0.005, 0.3, 0.8, 0.2, 0.4)
			config.osc_b = true
			config.osc_b_sync = true
			config.osc_b_mix = 1.0
			config.osc_b_pitch_modulation = _parameter(9.0, -48.0, 48.0, _envelope(0.001, 0.7, 0.3, 0.3), 18.0)
			return _low_passed(config, 5000.0, 0.5)
		"fm_bell":
			# Two sines at 1 : 3.5, the modulation dying away before the tone.
			var config := _enveloped(0, 0.001, 3.0, 0.0, 2.0, 0.5)
			config.osc_b = true
			config.osc_b_waveform = 0
			config.osc_b_mix = 0.0
			config.osc_b_pitch = 21.69
			config.osc_b_fm_modulation = _parameter(0.3, 0.0, 12.0, _envelope(0.001, 1.8, 0.0, 1.5), 3.5)
			return config
		"metal_hit":
			# Two inharmonic squares and sines, ring and phase modulated.
			var config := _enveloped(0, 0.0005, 0.7, 0.0, 0.5, 0.8)
			config.osc_b = true
			config.osc_b_waveform = 1
			config.osc_b_mix = 0.0
			config.osc_b_pitch = 17.4
			config.osc_b_ring = 0.6
			config.osc_b_fm_modulation = _parameter(1.0, 0.0, 12.0, _envelope(0.001, 0.25, 0.0, 0.2), 5.0)
			return config
		_:
			# A low saw over brown noise, shaken by a square an octave down.
			var config := _enveloped(3, 0.2, 0.3, 0.9, 0.4, 0.6)
			config.middle_waveform = 15 # Brown noise
			config.top_waveform = 16 # Pitched noise
			config.waveform_modulation = _parameter(0.35, 0.0, 1.0)
			var wobble := LFO.new()
			wobble.rate = 11.0
			config.pitch_modulation.source = wobble
			config.pitch_modulation.mod_amount = 0.4
			config.osc_b = true
			config.osc_b_waveform = 9 # Sub square
			config.osc_b_mix = 0.3
			config.osc_b_fm = 1.5
			return _low_passed(config, 700.0, 0.5)


func _layer(config: SynthConfiguration, settings := {}) -> SynthLayer:
	var layer := SynthLayer.new()
	layer.configuration = config
	for key: String in settings:
		layer.set(key, settings[key])
	return layer


func _layers(name: String) -> Array[SynthLayer]:
	match name:
		"click_kick":
			# A kick body, a noise click, and on a hard hit a knock an octave up.
			var click := _enveloped(7, 0.0005, 0.012, 0.0, 0.01, 0.25)
			var high := HighPassFilter.new()
			var cutoff := ModulatedParameter.new()
			cutoff.mod_min = 20.0
			cutoff.mod_max = 20000.0
			cutoff.base_value = 2500.0
			high.cutoff_parameter = cutoff
			var effects := EffectChain.new()
			effects.add_effect(high)
			click.effect_chain = effects
			return [_layer(_from_preset("KickDrumPreset")), _layer(click, {"volume_db": -6.0}),
					_layer(_enveloped(2, 0.001, 0.06, 0.0, 0.02, 0.4), {"transpose": 12.0, "velocity_low": 0.9})]
		"sub_pad":
			var sub := _enveloped(0, 0.4, 0.5, 0.8, 0.8, 0.3)
			return [_layer(_from_preset("PadSynthPreset")), _layer(sub, {"transpose": -12.0, "volume_db": -6.0})]
		_:
			var bell := _enveloped(0, 0.002, 1.2, 0.0, 0.6, 0.2)
			return [_layer(_from_preset("NylonStringPreset")),
					_layer(bell, {"transpose": 24.0, "volume_db": -10.0}),
					_layer(bell, {"transpose": 31.0, "detune": 6.0, "volume_db": -18.0})]


func _write_kit(name: String) -> bool:
	var config := SynthDrumKitConfiguration.new()
	var sounds := {}
	var pieces: Array[SynthDrumKitPiece] = []
	for entry: Array in KIT_PIECES:
		if not sounds.has(entry[1]):
			var file: SynthConfiguration = load("%s/drums/%s.tres" % [ROOT, entry[1]])
			sounds[entry[1]] = file.duplicate(true)
		var piece := SynthDrumKitPiece.new()
		piece.key = entry[0]
		piece.configuration = sounds[entry[1]]
		# A file's headroom_db does not act inside a kit.
		piece.volume_db = snappedf(KITS[name][2] - (sounds[entry[1]] as SynthConfiguration).headroom_db + entry[2], 0.1)
		piece.pan = entry[3]
		piece.choke_group = entry[4]
		piece.play_note = entry[5]
		pieces.append(piece)
	config.pieces = pieces
	return _save(config, name, KITS[name])


func _write_layered(name: String) -> bool:
	var config := SynthLayeredConfiguration.new()
	config.layers = _layers(name)
	return _save(config, name, LAYERED[name])


func _write(type: String) -> bool:
	return _save(_from_preset(type), type.trim_prefix("Synth").trim_suffix("Preset").to_snake_case(), PRESETS[type])


func _save(config: SynthConfiguration, name: String, entry: Array) -> bool:
	var path: String = "%s/%s/%s.tres" % [ROOT, entry[0], name]
	if ResourceLoader.exists(path):
		# A file keeps its level and metadata: only the sound follows the class.
		var old: SynthConfiguration = load(path)
		config.headroom_db = old.headroom_db
		for key in old.get_meta_list():
			config.set_meta(key, old.get_meta(key))
		config.take_over_path(path)
	else:
		config.set_meta("synth_note", entry[1])
		config.set_meta("synth_tags", PackedStringArray(entry[3]))
		config.headroom_db = entry[2]
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var error := ResourceSaver.save(config, path)
	if error != OK:
		push_error("%s: %s" % [path, error_string(error)])
		return false
	return true

