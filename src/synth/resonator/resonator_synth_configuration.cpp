#include "resonator_synth_configuration.h"
#include "../effects/effect_chain.h"
#include "resonator_synth_preset.h"
#include <godot_cpp/core/class_db.hpp>

namespace godot {

void ResonatorSynthConfiguration::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_mode", "mode"), &ResonatorSynthConfiguration::set_mode);
	ClassDB::bind_method(D_METHOD("get_mode"), &ResonatorSynthConfiguration::get_mode);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "mode", PROPERTY_HINT_ENUM, "String,Modal"), "set_mode", "get_mode");

	ClassDB::bind_method(D_METHOD("set_base_value", "index", "value"), &ResonatorSynthConfiguration::set_base_value);
	ClassDB::bind_method(D_METHOD("get_base_value", "index"), &ResonatorSynthConfiguration::get_base_value);
	ClassDB::bind_method(D_METHOD("set_modulation", "index", "param"), &ResonatorSynthConfiguration::set_modulation);
	ClassDB::bind_method(D_METHOD("get_modulation", "index"), &ResonatorSynthConfiguration::get_modulation);
	// Base values come first: on load, the saved ModulatedParameter then wins.
	for (int i = 0; i < RESONATOR_PARAM_COUNT; i++) {
		ClassDB::add_property(get_class_static(),
				PropertyInfo(Variant::FLOAT, RESONATOR_PARAMS[i].name, PROPERTY_HINT_RANGE, RESONATOR_PARAMS[i].hint),
				"set_base_value", "get_base_value", i);
	}
	for (int i = 0; i < RESONATOR_PARAM_COUNT; i++) {
		ClassDB::add_property(get_class_static(),
				PropertyInfo(Variant::OBJECT, String(RESONATOR_PARAMS[i].name) + "_modulation", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
				"set_modulation", "get_modulation", i);
	}

	ClassDB::bind_method(D_METHOD("set_effect_chain", "chain"), &ResonatorSynthConfiguration::set_voice_effect_chain);
	ClassDB::bind_method(D_METHOD("get_effect_chain"), &ResonatorSynthConfiguration::get_voice_effect_chain);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "effect_chain", PROPERTY_HINT_RESOURCE_TYPE, "EffectChain"), "set_effect_chain", "get_effect_chain");

	ClassDB::bind_method(D_METHOD("set_preset", "preset"), &ResonatorSynthConfiguration::set_preset);
	ClassDB::bind_method(D_METHOD("get_preset"), &ResonatorSynthConfiguration::get_preset);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "preset", PROPERTY_HINT_RESOURCE_TYPE, "ResonatorSynthPreset"), "set_preset", "get_preset");
}

ResonatorSynthConfiguration::ResonatorSynthConfiguration() {
	// All of them from the start: AudioSynthPlayer.set_parameter() only keeps a
	// value in a parameter the configuration has.
	for (int i = 0; i < RESONATOR_PARAM_COUNT; i++) {
		set_parameter(RESONATOR_PARAMS[i].name, make_parameter(i, RESONATOR_PARAMS[i].def));
	}
}

ResonatorSynthConfiguration::~ResonatorSynthConfiguration() {
}

Ref<ModulatedParameter> ResonatorSynthConfiguration::make_parameter(int p_index, float p_value) {
	Ref<ModulatedParameter> param = memnew(ModulatedParameter);
	param->set_mod_min(RESONATOR_PARAMS[p_index].min);
	param->set_mod_max(RESONATOR_PARAMS[p_index].max);
	param->set_base_value(p_value);
	return param;
}

void ResonatorSynthConfiguration::set_base_value(int p_index, float p_value) {
	ERR_FAIL_INDEX(p_index, RESONATOR_PARAM_COUNT);
	const Ref<ModulatedParameter> param = get_parameter(RESONATOR_PARAMS[p_index].name);
	if (param.is_valid()) {
		param->set_base_value(p_value);
	} else {
		set_parameter(RESONATOR_PARAMS[p_index].name, make_parameter(p_index, p_value));
	}
}

float ResonatorSynthConfiguration::get_base_value(int p_index) const {
	ERR_FAIL_INDEX_V(p_index, RESONATOR_PARAM_COUNT, 0.0f);
	const Ref<ModulatedParameter> param = get_parameter(RESONATOR_PARAMS[p_index].name);
	return param.is_valid() ? param->get_base_value() : RESONATOR_PARAMS[p_index].def;
}

void ResonatorSynthConfiguration::set_modulation(int p_index, const Ref<ModulatedParameter> &p_param) {
	ERR_FAIL_INDEX(p_index, RESONATOR_PARAM_COUNT);
	if (p_param.is_valid()) {
		set_parameter(RESONATOR_PARAMS[p_index].name, p_param);
	}
}

Ref<ModulatedParameter> ResonatorSynthConfiguration::get_modulation(int p_index) const {
	ERR_FAIL_INDEX_V(p_index, RESONATOR_PARAM_COUNT, Ref<ModulatedParameter>());
	return get_parameter(RESONATOR_PARAMS[p_index].name);
}

Ref<AudioStreamGeneratorEngine> ResonatorSynthConfiguration::create_engine() const {
	Ref<ResonatorEngine> engine = memnew(ResonatorEngine);
	engine->set_mode(mode);
	engine->set_mod_update_rate(get_mod_update_rate());
	engine->set_reset_phase_on_note(get_reset_phase_on_note());

	// Every parameter exists on the engine, so controls like "decay" resolve.
	for (int i = 0; i < RESONATOR_PARAM_COUNT; i++) {
		const Ref<ModulatedParameter> param = get_parameter(RESONATOR_PARAMS[i].name);
		engine->set_parameter(RESONATOR_PARAMS[i].name, param.is_valid() ? param->duplicate() : make_parameter(i, RESONATOR_PARAMS[i].def));
	}
	// On every voice, so that a note can set it as a control.
	Ref<ModulatedParameter> seed = memnew(ModulatedParameter);
	seed->set_mod_max(16777215.0f);
	engine->set_parameter("seed", seed);
	if (get_effect_chain().is_valid()) {
		engine->set_effect_chain(get_effect_chain()->duplicate());
	}
	return engine;
}

void ResonatorSynthConfiguration::set_preset(const Ref<ResonatorSynthPreset> &p_preset) {
	if (p_preset.is_null()) {
		return;
	}
	const Ref<ResonatorConfigurationPrototype> source = p_preset->get_configuration();
	if (source.is_null()) {
		return;
	}
	mode = source->mode;
	// Fresh parameters: a preset drops earlier modulation.
	for (int i = 0; i < RESONATOR_PARAM_COUNT; i++) {
		set_parameter(RESONATOR_PARAMS[i].name, make_parameter(i, source->values[i]));
	}
	set_effect_chain(source->effects);
	notify_property_list_changed();
	emit_changed();
}

Ref<ResonatorSynthPreset> ResonatorSynthConfiguration::get_preset() const {
	return Ref<ResonatorSynthPreset>();
}

} // namespace godot
