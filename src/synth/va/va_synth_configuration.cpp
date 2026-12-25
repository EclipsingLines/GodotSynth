#include "va_synth_configuration.h"
#include "../core/audio_stream_generator_engine.h"
#include "../core/modulated_parameter.h"
#include "../mod/adsr/adsr.h"
#include "va_configuration_prototype.h"
#include "va_oscillator_engine.h"
#include "va_synth_preset.h"
#include <godot_cpp/classes/engine.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {

// Define static parameter name constants
const char *VASynthConfiguration::PARAM_WAVEFORM = "waveform";
const char *VASynthConfiguration::PARAM_AMPLITUDE = "amplitude";
const char *VASynthConfiguration::PARAM_PITCH = "pitch";
const char *VASynthConfiguration::PARAM_PULSE_WIDTH = "pulse_width";
const char *VASynthConfiguration::PARAM_SEED = "seed";
const char *VASynthConfiguration::PARAM_UNISON_DETUNE = "unison_detune";
const char *VASynthConfiguration::PARAM_UNISON_SPREAD = "unison_spread";
const char *VASynthConfiguration::PARAM_OSC_B_PITCH = "osc_b_pitch";
const char *VASynthConfiguration::PARAM_OSC_B_MIX = "osc_b_mix";
const char *VASynthConfiguration::PARAM_OSC_B_RING = "osc_b_ring";
const char *VASynthConfiguration::PARAM_OSC_B_FM = "osc_b_fm";
const char *const VASynthConfiguration::OPTIONAL_NAMES[OPTIONAL_COUNT] = { "unison_detune", "unison_spread", "osc_b_pitch", "osc_b_mix", "osc_b_ring", "osc_b_fm" };

void VASynthConfiguration::_bind_methods() {
	// Bind waveform properties
	ClassDB::bind_method(D_METHOD("set_bottom_waveform", "type"), &VASynthConfiguration::set_bottom_waveform);
	ClassDB::bind_method(D_METHOD("get_bottom_waveform"), &VASynthConfiguration::get_bottom_waveform);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "bottom_waveform", PROPERTY_HINT_ENUM, WAVE_ENUM_VALUES),
			"set_bottom_waveform", "get_bottom_waveform");

	ClassDB::bind_method(D_METHOD("set_middle_waveform", "type"), &VASynthConfiguration::set_middle_waveform);
	ClassDB::bind_method(D_METHOD("get_middle_waveform"), &VASynthConfiguration::get_middle_waveform);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "middle_waveform", PROPERTY_HINT_ENUM, WAVE_ENUM_VALUES),
			"set_middle_waveform", "get_middle_waveform");

	ClassDB::bind_method(D_METHOD("set_top_waveform", "type"), &VASynthConfiguration::set_top_waveform);
	ClassDB::bind_method(D_METHOD("get_top_waveform"), &VASynthConfiguration::get_top_waveform);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "top_waveform", PROPERTY_HINT_ENUM, WAVE_ENUM_VALUES), "set_top_waveform",
			"get_top_waveform");

	// Bind base value properties
	ClassDB::bind_method(D_METHOD("set_waveform_base_value", "value"), &VASynthConfiguration::set_waveform_base_value);
	ClassDB::bind_method(D_METHOD("get_waveform_base_value"), &VASynthConfiguration::get_waveform_base_value);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "waveform", PROPERTY_HINT_RANGE, "0,1,0.01"),
			"set_waveform_base_value", "get_waveform_base_value");

	ClassDB::bind_method(D_METHOD("set_waveform_parameter", "param"), &VASynthConfiguration::set_waveform_parameter);
	ClassDB::bind_method(D_METHOD("get_waveform_parameter"), &VASynthConfiguration::get_waveform_parameter);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "waveform_modulation", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
			"set_waveform_parameter", "get_waveform_parameter");

	ClassDB::bind_method(D_METHOD("set_amplitude_base_value", "value"), &VASynthConfiguration::set_amplitude_base_value);
	ClassDB::bind_method(D_METHOD("get_amplitude_base_value"), &VASynthConfiguration::get_amplitude_base_value);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "amplitude", PROPERTY_HINT_RANGE, "0,1,0.01"),
			"set_amplitude_base_value", "get_amplitude_base_value");

	ClassDB::bind_method(D_METHOD("set_amplitude_parameter", "param"), &VASynthConfiguration::set_amplitude_parameter);
	ClassDB::bind_method(D_METHOD("get_amplitude_parameter"), &VASynthConfiguration::get_amplitude_parameter);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "amplitude_modulation", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
			"set_amplitude_parameter", "get_amplitude_parameter");

	ClassDB::bind_method(D_METHOD("set_pitch_base_value", "value"), &VASynthConfiguration::set_pitch_base_value);
	ClassDB::bind_method(D_METHOD("get_pitch_base_value"), &VASynthConfiguration::get_pitch_base_value);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "pitch", PROPERTY_HINT_RANGE, "-24,24,0.01,or_less,or_greater"),
			"set_pitch_base_value", "get_pitch_base_value");

	ClassDB::bind_method(D_METHOD("set_pitch_parameter", "param"), &VASynthConfiguration::set_pitch_parameter);
	ClassDB::bind_method(D_METHOD("get_pitch_parameter"), &VASynthConfiguration::get_pitch_parameter);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "pitch_modulation", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
			"set_pitch_parameter", "get_pitch_parameter");

	ClassDB::bind_method(D_METHOD("set_pulse_width_base_value", "value"), &VASynthConfiguration::set_pulse_width_base_value);
	ClassDB::bind_method(D_METHOD("get_pulse_width_base_value"), &VASynthConfiguration::get_pulse_width_base_value);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "pulse_width", PROPERTY_HINT_RANGE, "0,1,0.01"),
			"set_pulse_width_base_value", "get_pulse_width_base_value");

	ClassDB::bind_method(D_METHOD("set_pulse_width_parameter", "param"), &VASynthConfiguration::set_pulse_width_parameter);
	ClassDB::bind_method(D_METHOD("get_pulse_width_parameter"), &VASynthConfiguration::get_pulse_width_parameter);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "pulse_width_modulation", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
			"set_pulse_width_parameter", "get_pulse_width_parameter");

	// The prefixes end in "_": a property that is the prefix itself would have no
	// label in the inspector.
	ADD_GROUP("Unison", "unison_");
	ClassDB::bind_method(D_METHOD("set_unison", "count"), &VASynthConfiguration::set_unison);
	ClassDB::bind_method(D_METHOD("get_unison"), &VASynthConfiguration::get_unison);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "unison", PROPERTY_HINT_RANGE, "1,7,1"), "set_unison", "get_unison");
	ClassDB::bind_method(D_METHOD("set_unison_detune", "cents"), &VASynthConfiguration::set_unison_detune);
	ClassDB::bind_method(D_METHOD("get_unison_detune"), &VASynthConfiguration::get_unison_detune);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "unison_detune", PROPERTY_HINT_RANGE, "0,100,0.1,suffix:cents"), "set_unison_detune", "get_unison_detune");
	ClassDB::bind_method(D_METHOD("set_unison_detune_parameter", "param"), &VASynthConfiguration::set_unison_detune_parameter);
	ClassDB::bind_method(D_METHOD("get_unison_detune_parameter"), &VASynthConfiguration::get_unison_detune_parameter);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "unison_detune_modulation", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
			"set_unison_detune_parameter", "get_unison_detune_parameter");
	ClassDB::bind_method(D_METHOD("set_unison_spread", "spread"), &VASynthConfiguration::set_unison_spread);
	ClassDB::bind_method(D_METHOD("get_unison_spread"), &VASynthConfiguration::get_unison_spread);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "unison_spread", PROPERTY_HINT_RANGE, "0,1,0.01"), "set_unison_spread", "get_unison_spread");
	ClassDB::bind_method(D_METHOD("set_unison_spread_parameter", "param"), &VASynthConfiguration::set_unison_spread_parameter);
	ClassDB::bind_method(D_METHOD("get_unison_spread_parameter"), &VASynthConfiguration::get_unison_spread_parameter);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "unison_spread_modulation", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
			"set_unison_spread_parameter", "get_unison_spread_parameter");
	ADD_GROUP("Oscillator B", "osc_b_");
	ClassDB::bind_method(D_METHOD("set_osc_b", "enabled"), &VASynthConfiguration::set_osc_b);
	ClassDB::bind_method(D_METHOD("get_osc_b"), &VASynthConfiguration::get_osc_b);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "osc_b"), "set_osc_b", "get_osc_b");
	ClassDB::bind_method(D_METHOD("set_osc_b_waveform", "type"), &VASynthConfiguration::set_osc_b_waveform);
	ClassDB::bind_method(D_METHOD("get_osc_b_waveform"), &VASynthConfiguration::get_osc_b_waveform);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "osc_b_waveform", PROPERTY_HINT_ENUM, WAVE_ENUM_VALUES), "set_osc_b_waveform", "get_osc_b_waveform");
	ClassDB::bind_method(D_METHOD("set_osc_b_sync", "sync"), &VASynthConfiguration::set_osc_b_sync);
	ClassDB::bind_method(D_METHOD("get_osc_b_sync"), &VASynthConfiguration::get_osc_b_sync);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "osc_b_sync"), "set_osc_b_sync", "get_osc_b_sync");
	ClassDB::bind_method(D_METHOD("set_osc_b_pitch", "value"), &VASynthConfiguration::set_osc_b_pitch);
	ClassDB::bind_method(D_METHOD("get_osc_b_pitch"), &VASynthConfiguration::get_osc_b_pitch);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "osc_b_pitch", PROPERTY_HINT_RANGE, "-48,48,0.01,suffix:semitones"), "set_osc_b_pitch", "get_osc_b_pitch");
	ClassDB::bind_method(D_METHOD("set_osc_b_pitch_parameter", "param"), &VASynthConfiguration::set_osc_b_pitch_parameter);
	ClassDB::bind_method(D_METHOD("get_osc_b_pitch_parameter"), &VASynthConfiguration::get_osc_b_pitch_parameter);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "osc_b_pitch_modulation", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
			"set_osc_b_pitch_parameter", "get_osc_b_pitch_parameter");
	ClassDB::bind_method(D_METHOD("set_osc_b_mix", "value"), &VASynthConfiguration::set_osc_b_mix);
	ClassDB::bind_method(D_METHOD("get_osc_b_mix"), &VASynthConfiguration::get_osc_b_mix);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "osc_b_mix", PROPERTY_HINT_RANGE, "0,1,0.01"), "set_osc_b_mix", "get_osc_b_mix");
	ClassDB::bind_method(D_METHOD("set_osc_b_mix_parameter", "param"), &VASynthConfiguration::set_osc_b_mix_parameter);
	ClassDB::bind_method(D_METHOD("get_osc_b_mix_parameter"), &VASynthConfiguration::get_osc_b_mix_parameter);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "osc_b_mix_modulation", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
			"set_osc_b_mix_parameter", "get_osc_b_mix_parameter");
	ClassDB::bind_method(D_METHOD("set_osc_b_ring", "value"), &VASynthConfiguration::set_osc_b_ring);
	ClassDB::bind_method(D_METHOD("get_osc_b_ring"), &VASynthConfiguration::get_osc_b_ring);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "osc_b_ring", PROPERTY_HINT_RANGE, "0,1,0.01"), "set_osc_b_ring", "get_osc_b_ring");
	ClassDB::bind_method(D_METHOD("set_osc_b_ring_parameter", "param"), &VASynthConfiguration::set_osc_b_ring_parameter);
	ClassDB::bind_method(D_METHOD("get_osc_b_ring_parameter"), &VASynthConfiguration::get_osc_b_ring_parameter);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "osc_b_ring_modulation", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
			"set_osc_b_ring_parameter", "get_osc_b_ring_parameter");
	ClassDB::bind_method(D_METHOD("set_osc_b_fm", "value"), &VASynthConfiguration::set_osc_b_fm);
	ClassDB::bind_method(D_METHOD("get_osc_b_fm"), &VASynthConfiguration::get_osc_b_fm);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "osc_b_fm", PROPERTY_HINT_RANGE, "0,12,0.01"), "set_osc_b_fm", "get_osc_b_fm");
	ClassDB::bind_method(D_METHOD("set_osc_b_fm_parameter", "param"), &VASynthConfiguration::set_osc_b_fm_parameter);
	ClassDB::bind_method(D_METHOD("get_osc_b_fm_parameter"), &VASynthConfiguration::get_osc_b_fm_parameter);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "osc_b_fm_modulation", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
			"set_osc_b_fm_parameter", "get_osc_b_fm_parameter");
	// Ends the group.
	ADD_GROUP("", "");

	ClassDB::bind_method(D_METHOD("set_effect_chain", "chain"), &SynthConfiguration::set_effect_chain);
	ClassDB::bind_method(D_METHOD("get_effect_chain"), &SynthConfiguration::get_effect_chain);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "effect_chain", PROPERTY_HINT_RESOURCE_TYPE, "EffectChain"), "set_effect_chain", "get_effect_chain");

	// Preset property
	ClassDB::bind_method(D_METHOD("set_preset", "preset"), &VASynthConfiguration::set_preset);
	ClassDB::bind_method(D_METHOD("get_preset"), &VASynthConfiguration::get_preset);
	// Editor only: a saved preset would be applied over the saved settings.
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "preset", PROPERTY_HINT_RESOURCE_TYPE, "VASynthPreset", PROPERTY_USAGE_EDITOR), "set_preset", "get_preset");
}

VASynthConfiguration::VASynthConfiguration() {
	// The editor shows the defaults at once; see ensure_parameters() for games.
	if (Engine::get_singleton()->is_editor_hint()) {
		Ref<VADefaultPreset> default_preset = memnew(VADefaultPreset);
		set_preset(default_preset);
		preset.unref(); // Not one the caller assigned
	}
}

bool VASynthConfiguration::has_sound_parameters() const {
	const Dictionary &all = raw_parameters();
	int optional = 0;
	for (const char *name : OPTIONAL_NAMES) {
		optional += all.has(name);
	}
	return all.size() > optional;
}

void VASynthConfiguration::ensure_parameters() const {
	if (has_sound_parameters()) {
		return;
	}
	VASynthConfiguration *self = const_cast<VASynthConfiguration *>(this);
	Ref<VADefaultPreset> default_preset = memnew(VADefaultPreset);
	const Ref<VAConfigurationPrototype> source = default_preset->get_configuration();
	// The waveforms and the effect chain may have been set already: parameters only.
	const char *names[BASE_COUNT] = { PARAM_WAVEFORM, PARAM_AMPLITUDE, PARAM_PITCH, PARAM_PULSE_WIDTH };
	const Ref<ModulatedParameter> params[BASE_COUNT] = { source->waveform, source->amplitude, source->pitch, source->pulse_width };
	for (int i = 0; i < BASE_COUNT; i++) {
		if (has_early_value[i]) {
			params[i]->set_base_value(early_values[i]);
		}
		self->set_parameter(names[i], params[i]);
	}
	self->waveform_position = params[0]->get_base_value();
}

void VASynthConfiguration::_validate_property(PropertyInfo &p_property) const {
	// The number of a parameter that is missing reads 0. Saved, it would become the
	// base value of the parameter the editor fills in when it loads the file.
	const char *names[BASE_COUNT] = { PARAM_WAVEFORM, PARAM_AMPLITUDE, PARAM_PITCH, PARAM_PULSE_WIDTH };
	for (const char *name : names) {
		if (p_property.name == StringName(name) && has_sound_parameters() && get_parameter(name).is_null()) {
			p_property.usage &= ~PROPERTY_USAGE_STORAGE;
		}
	}
}

void VASynthConfiguration::set_base_value(int p_index, const char *p_name, float p_value) {
	if (!has_sound_parameters()) {
		early_values[p_index] = p_value;
		has_early_value[p_index] = true;
		return;
	}
	const Ref<ModulatedParameter> param = get_parameter(p_name);
	if (param.is_valid()) {
		param->set_base_value(p_value);
	}
}

VASynthConfiguration::~VASynthConfiguration() {
}

Ref<AudioStreamGeneratorEngine> VASynthConfiguration::create_engine() const {
	// Create a VA engine instance
	// The caller sets the real sample rate (AudioServer mix rate) afterwards.
	Ref<VAOscillatorEngine> engine = memnew(VAOscillatorEngine);

	// Configure the engine with our parameters
	engine->set_bottom_waveform(bottom_waveform);
	engine->set_middle_waveform(middle_waveform);
	engine->set_top_waveform(top_waveform);
	engine->set_unison(unison);
	engine->set_osc_b(osc_b);
	engine->set_osc_b_sync(osc_b_sync);
	engine->set_osc_b_waveform(osc_b_waveform);

	// Transfer all parameters to the engine
	Dictionary params = get_parameters();
	Array param_names = params.keys();
	for (int i = 0; i < param_names.size(); i++) {
		String name = param_names[i];
		Ref<ModulatedParameter> param = params[name];
		if (param.is_valid()) {
			engine->set_parameter(name, param->duplicate());
		}
	}

	// "seed" exists on every voice, so that a note can set it as a control. It is
	// not part of the sound, so the resource does not save it.
	if (!params.has(PARAM_SEED)) {
		Ref<ModulatedParameter> seed = memnew(ModulatedParameter);
		seed->set_mod_max(16777215.0f); // The largest step-1 range a float holds
		engine->set_parameter(PARAM_SEED, seed);
	}

	// Like "seed", on every voice, so that they can be set by name.
	for (const char *name : OPTIONAL_NAMES) {
		if (!params.has(name)) {
			engine->set_parameter(name, make_optional_parameter(name));
		}
	}

	// Set effect chain if available
	if (get_effect_chain().is_valid()) {
		engine->set_effect_chain(get_effect_chain()->duplicate());
	}

	// Set the modulation update rate
	engine->set_mod_update_rate(get_mod_update_rate());
	engine->set_reset_phase_on_note(get_reset_phase_on_note());

	return engine;
}

// Implement the setters and getters
void VASynthConfiguration::set_bottom_waveform(WaveHelper::WaveType p_type) {
	bottom_waveform = p_type;
}

WaveHelper::WaveType VASynthConfiguration::get_bottom_waveform() const {
	return bottom_waveform;
}

void VASynthConfiguration::set_middle_waveform(WaveHelper::WaveType p_type) {
	middle_waveform = p_type;
}

WaveHelper::WaveType VASynthConfiguration::get_middle_waveform() const {
	return middle_waveform;
}

void VASynthConfiguration::set_top_waveform(WaveHelper::WaveType p_type) {
	top_waveform = p_type;
}

WaveHelper::WaveType VASynthConfiguration::get_top_waveform() const {
	return top_waveform;
}

// Direct modulated parameter accessors
void VASynthConfiguration::set_waveform_parameter(const Ref<ModulatedParameter> &p_param) {
	if (p_param.is_valid()) {
		// Store the current waveform position
		waveform_position = p_param->get_base_value();
		set_parameter(PARAM_WAVEFORM, p_param);
	}
}

Ref<ModulatedParameter> VASynthConfiguration::get_waveform_parameter() const {
	return get_parameter(PARAM_WAVEFORM);
}

void VASynthConfiguration::set_waveform_base_value(float p_value) {
	set_base_value(0, PARAM_WAVEFORM, p_value);
	waveform_position = p_value; // Update stored position
}

float VASynthConfiguration::get_waveform_base_value() const {
	Ref<ModulatedParameter> param = get_waveform_parameter();
	if (param.is_valid()) {
		return param->get_base_value();
	}
	return 0.0f;
}

void VASynthConfiguration::set_amplitude_parameter(const Ref<ModulatedParameter> &p_param) {
	if (p_param.is_valid()) {
		set_parameter(PARAM_AMPLITUDE, p_param);
	}
}

Ref<ModulatedParameter> VASynthConfiguration::get_amplitude_parameter() const {
	return get_parameter(PARAM_AMPLITUDE);
}

void VASynthConfiguration::set_amplitude_base_value(float p_value) {
	set_base_value(1, PARAM_AMPLITUDE, p_value);
}

float VASynthConfiguration::get_amplitude_base_value() const {
	Ref<ModulatedParameter> param = get_amplitude_parameter();
	if (param.is_valid()) {
		return param->get_base_value();
	}
	return 0.0f;
}

void VASynthConfiguration::set_pitch_parameter(const Ref<ModulatedParameter> &p_param) {
	if (p_param.is_valid()) {
		set_parameter(PARAM_PITCH, p_param);
	}
}

Ref<ModulatedParameter> VASynthConfiguration::get_pitch_parameter() const {
	return get_parameter(PARAM_PITCH);
}

void VASynthConfiguration::set_pitch_base_value(float p_value) {
	set_base_value(2, PARAM_PITCH, p_value);
}

float VASynthConfiguration::get_pitch_base_value() const {
	Ref<ModulatedParameter> param = get_pitch_parameter();
	if (param.is_valid()) {
		return param->get_base_value();
	}
	return 0.0f;
}

void VASynthConfiguration::set_pulse_width_parameter(const Ref<ModulatedParameter> &p_param) {
	if (p_param.is_valid()) {
		set_parameter(PARAM_PULSE_WIDTH, p_param);
	}
}

Ref<ModulatedParameter> VASynthConfiguration::get_pulse_width_parameter() const {
	return get_parameter(PARAM_PULSE_WIDTH);
}

void VASynthConfiguration::set_pulse_width_base_value(float p_value) {
	set_base_value(3, PARAM_PULSE_WIDTH, p_value);
}

float VASynthConfiguration::get_pulse_width_base_value() const {
	Ref<ModulatedParameter> param = get_pulse_width_parameter();
	if (param.is_valid()) {
		return param->get_base_value();
	}
	return 0.0f;
}

void VASynthConfiguration::set_unison(int p_count) {
	unison = CLAMP(p_count, 1, 7);
	emit_changed();
}

Ref<ModulatedParameter> VASynthConfiguration::make_optional_parameter(const String &p_name) {
	Ref<ModulatedParameter> param = memnew(ModulatedParameter);
	if (p_name == PARAM_UNISON_DETUNE) {
		param->set_mod_max(MAX_UNISON_DETUNE);
		param->set_base_value(DEFAULT_UNISON_DETUNE);
	} else if (p_name == PARAM_OSC_B_PITCH) {
		param->set_mod_min(-MAX_OSC_B_PITCH);
		param->set_mod_max(MAX_OSC_B_PITCH);
		param->set_base_value(0.0f);
	} else if (p_name == PARAM_OSC_B_MIX) {
		param->set_base_value(DEFAULT_OSC_B_MIX);
	} else if (p_name == PARAM_OSC_B_FM) {
		param->set_mod_max(MAX_OSC_B_FM);
		param->set_base_value(0.0f);
	} else if (p_name == PARAM_OSC_B_RING) {
		param->set_base_value(0.0f);
	}
	return param;
}

// Without ensure_parameters(): a file that leaves parameters out keeps them out.
Ref<ModulatedParameter> VASynthConfiguration::find_optional_parameter(const char *p_name) const {
	if (raw_parameters().has(p_name)) {
		return raw_parameters()[p_name];
	}
	return Ref<ModulatedParameter>();
}

Ref<ModulatedParameter> VASynthConfiguration::require_optional_parameter(const String &p_name) {
	for (const char *name : OPTIONAL_NAMES) {
		if (p_name == name) {
			Ref<ModulatedParameter> param = find_optional_parameter(name);
			if (param.is_null()) {
				param = make_optional_parameter(p_name);
				set_parameter(name, param);
			}
			return param;
		}
	}
	return Ref<ModulatedParameter>();
}

float VASynthConfiguration::get_optional_value(const char *p_name) const {
	const Ref<ModulatedParameter> param = find_optional_parameter(p_name);
	return param.is_valid() ? param->get_base_value() : make_optional_parameter(p_name)->get_base_value();
}

// The default makes no parameter, so that a sound that leaves it alone does not
// save one.
void VASynthConfiguration::set_optional_value(const char *p_name, float p_value) {
	if (find_optional_parameter(p_name).is_null() && p_value == make_optional_parameter(p_name)->get_base_value()) {
		return;
	}
	require_optional_parameter(p_name)->set_base_value(p_value);
}

void VASynthConfiguration::set_optional_source(const char *p_name, const Ref<ModulatedParameter> &p_param) {
	if (p_param.is_valid()) {
		set_parameter(p_name, p_param);
	}
}

void VASynthConfiguration::set_osc_b(bool p_enabled) {
	osc_b = p_enabled;
	emit_changed();
}

void VASynthConfiguration::set_osc_b_sync(bool p_sync) {
	osc_b_sync = p_sync;
	emit_changed();
}

void VASynthConfiguration::set_osc_b_waveform(WaveHelper::WaveType p_type) {
	osc_b_waveform = p_type;
	emit_changed();
}

void VASynthConfiguration::set_unison_detune(float p_value) {
	set_optional_value(PARAM_UNISON_DETUNE, p_value);
}

float VASynthConfiguration::get_unison_detune() const {
	return get_optional_value(PARAM_UNISON_DETUNE);
}

void VASynthConfiguration::set_unison_detune_parameter(const Ref<ModulatedParameter> &p_param) {
	set_optional_source(PARAM_UNISON_DETUNE, p_param);
}

Ref<ModulatedParameter> VASynthConfiguration::get_unison_detune_parameter() const {
	return find_optional_parameter(PARAM_UNISON_DETUNE);
}

void VASynthConfiguration::set_unison_spread(float p_value) {
	set_optional_value(PARAM_UNISON_SPREAD, p_value);
}

float VASynthConfiguration::get_unison_spread() const {
	return get_optional_value(PARAM_UNISON_SPREAD);
}

void VASynthConfiguration::set_unison_spread_parameter(const Ref<ModulatedParameter> &p_param) {
	set_optional_source(PARAM_UNISON_SPREAD, p_param);
}

Ref<ModulatedParameter> VASynthConfiguration::get_unison_spread_parameter() const {
	return find_optional_parameter(PARAM_UNISON_SPREAD);
}

void VASynthConfiguration::set_osc_b_pitch(float p_value) {
	set_optional_value(PARAM_OSC_B_PITCH, p_value);
}

float VASynthConfiguration::get_osc_b_pitch() const {
	return get_optional_value(PARAM_OSC_B_PITCH);
}

void VASynthConfiguration::set_osc_b_pitch_parameter(const Ref<ModulatedParameter> &p_param) {
	set_optional_source(PARAM_OSC_B_PITCH, p_param);
}

Ref<ModulatedParameter> VASynthConfiguration::get_osc_b_pitch_parameter() const {
	return find_optional_parameter(PARAM_OSC_B_PITCH);
}

void VASynthConfiguration::set_osc_b_mix(float p_value) {
	set_optional_value(PARAM_OSC_B_MIX, p_value);
}

float VASynthConfiguration::get_osc_b_mix() const {
	return get_optional_value(PARAM_OSC_B_MIX);
}

void VASynthConfiguration::set_osc_b_mix_parameter(const Ref<ModulatedParameter> &p_param) {
	set_optional_source(PARAM_OSC_B_MIX, p_param);
}

Ref<ModulatedParameter> VASynthConfiguration::get_osc_b_mix_parameter() const {
	return find_optional_parameter(PARAM_OSC_B_MIX);
}

void VASynthConfiguration::set_osc_b_ring(float p_value) {
	set_optional_value(PARAM_OSC_B_RING, p_value);
}

float VASynthConfiguration::get_osc_b_ring() const {
	return get_optional_value(PARAM_OSC_B_RING);
}

void VASynthConfiguration::set_osc_b_ring_parameter(const Ref<ModulatedParameter> &p_param) {
	set_optional_source(PARAM_OSC_B_RING, p_param);
}

Ref<ModulatedParameter> VASynthConfiguration::get_osc_b_ring_parameter() const {
	return find_optional_parameter(PARAM_OSC_B_RING);
}

void VASynthConfiguration::set_osc_b_fm(float p_value) {
	set_optional_value(PARAM_OSC_B_FM, p_value);
}

float VASynthConfiguration::get_osc_b_fm() const {
	return get_optional_value(PARAM_OSC_B_FM);
}

void VASynthConfiguration::set_osc_b_fm_parameter(const Ref<ModulatedParameter> &p_param) {
	set_optional_source(PARAM_OSC_B_FM, p_param);
}

Ref<ModulatedParameter> VASynthConfiguration::get_osc_b_fm_parameter() const {
	return find_optional_parameter(PARAM_OSC_B_FM);
}

// Preset management
void VASynthConfiguration::set_preset(const Ref<VASynthPreset> &p_preset) {
	preset = p_preset;
	if (p_preset.is_valid()) {
		Ref<VAConfigurationPrototype> source = p_preset->get_configuration();

		if (source.is_valid()) {
			// Apply the preset to this configuration
			// Copy waveform settings
			set_bottom_waveform(source->bottom_wave);
			set_middle_waveform(source->middle_wave);
			set_top_waveform(source->top_wave);

			// Copy parameters
			set_waveform_parameter(source->waveform);
			set_amplitude_parameter(source->amplitude);
			set_pitch_parameter(source->pitch);
			set_pulse_width_parameter(source->pulse_width);

			// Copy other properties as needed
			set_reset_phase_on_note(source->reset_phase_on_note);
			set_effect_chain(source->effects);
		}
	}
}

Ref<VASynthPreset> VASynthConfiguration::get_preset() const {
	return preset;
}

} // namespace godot
