#include "drum_synth_configuration.h"
#include "../effects/effect_chain.h"
#include "drum_synth_preset.h"
#include <godot_cpp/core/class_db.hpp>

namespace godot {

void SynthDrumConfiguration::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_model", "model"), &SynthDrumConfiguration::set_model);
	ClassDB::bind_method(D_METHOD("get_model"), &SynthDrumConfiguration::get_model);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "model", PROPERTY_HINT_ENUM, "Kick,Snare,Closed Hat,Open Hat,Clap,Tom,Rimshot,Cowbell,Cymbal"), "set_model", "get_model");

	ClassDB::bind_method(D_METHOD("set_base_value", "index", "value"), &SynthDrumConfiguration::set_base_value);
	ClassDB::bind_method(D_METHOD("get_base_value", "index"), &SynthDrumConfiguration::get_base_value);
	ClassDB::bind_method(D_METHOD("set_modulation", "index", "param"), &SynthDrumConfiguration::set_modulation);
	ClassDB::bind_method(D_METHOD("get_modulation", "index"), &SynthDrumConfiguration::get_modulation);
	// Base values come first: on load, the saved ModulatedParameter then wins.
	for (int i = 0; i < DRUM_PARAM_COUNT; i++) {
		ClassDB::add_property(get_class_static(),
				PropertyInfo(Variant::FLOAT, DRUM_PARAMS[i].name, PROPERTY_HINT_RANGE, DRUM_PARAMS[i].hint),
				"set_base_value", "get_base_value", i);
	}
	for (int i = 0; i < DRUM_PARAM_COUNT; i++) {
		ClassDB::add_property(get_class_static(),
				PropertyInfo(Variant::OBJECT, String(DRUM_PARAMS[i].name) + "_modulation", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
				"set_modulation", "get_modulation", i);
	}

	ClassDB::bind_method(D_METHOD("set_effect_chain", "chain"), &SynthDrumConfiguration::set_voice_effect_chain);
	ClassDB::bind_method(D_METHOD("get_effect_chain"), &SynthDrumConfiguration::get_voice_effect_chain);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "effect_chain", PROPERTY_HINT_RESOURCE_TYPE, "EffectChain"), "set_effect_chain", "get_effect_chain");

	ClassDB::bind_method(D_METHOD("set_preset", "preset"), &SynthDrumConfiguration::set_preset);
	ClassDB::bind_method(D_METHOD("get_preset"), &SynthDrumConfiguration::get_preset);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "preset", PROPERTY_HINT_RESOURCE_TYPE, "SynthDrumPreset"), "set_preset", "get_preset");
}

SynthDrumConfiguration::SynthDrumConfiguration() {
	// All of them from the start: AudioSynthPlayer.set_parameter() only keeps a
	// value in a parameter the configuration has.
	for (int i = 0; i < DRUM_PARAM_COUNT; i++) {
		set_parameter(DRUM_PARAMS[i].name, make_parameter(i, DRUM_PARAMS[i].def));
	}
}

SynthDrumConfiguration::~SynthDrumConfiguration() {
}

void SynthDrumConfiguration::set_model(SynthDrumEngine::Model p_model) {
	model = (SynthDrumEngine::Model)CLAMP((int)p_model, 0, SynthDrumEngine::MODEL_COUNT - 1);
	emit_changed();
}

Ref<ModulatedParameter> SynthDrumConfiguration::make_parameter(int p_index, float p_value) {
	Ref<ModulatedParameter> param = memnew(ModulatedParameter);
	param->set_mod_min(DRUM_PARAMS[p_index].min);
	param->set_mod_max(DRUM_PARAMS[p_index].max);
	param->set_base_value(p_value);
	return param;
}

void SynthDrumConfiguration::set_base_value(int p_index, float p_value) {
	ERR_FAIL_INDEX(p_index, DRUM_PARAM_COUNT);
	const Ref<ModulatedParameter> param = get_parameter(DRUM_PARAMS[p_index].name);
	if (param.is_valid()) {
		param->set_base_value(p_value);
	} else {
		set_parameter(DRUM_PARAMS[p_index].name, make_parameter(p_index, p_value));
	}
}

float SynthDrumConfiguration::get_base_value(int p_index) const {
	ERR_FAIL_INDEX_V(p_index, DRUM_PARAM_COUNT, 0.0f);
	const Ref<ModulatedParameter> param = get_parameter(DRUM_PARAMS[p_index].name);
	return param.is_valid() ? param->get_base_value() : DRUM_PARAMS[p_index].def;
}

void SynthDrumConfiguration::set_modulation(int p_index, const Ref<ModulatedParameter> &p_param) {
	ERR_FAIL_INDEX(p_index, DRUM_PARAM_COUNT);
	if (p_param.is_valid()) {
		set_parameter(DRUM_PARAMS[p_index].name, p_param);
	}
}

Ref<ModulatedParameter> SynthDrumConfiguration::get_modulation(int p_index) const {
	ERR_FAIL_INDEX_V(p_index, DRUM_PARAM_COUNT, Ref<ModulatedParameter>());
	return get_parameter(DRUM_PARAMS[p_index].name);
}

Ref<AudioStreamGeneratorEngine> SynthDrumConfiguration::create_engine() const {
	Ref<SynthDrumEngine> engine = memnew(SynthDrumEngine);
	engine->set_model(model);
	engine->set_mod_update_rate(get_mod_update_rate());
	engine->set_reset_phase_on_note(get_reset_phase_on_note());

	// Every parameter exists on the engine, so controls like "decay" resolve.
	for (int i = 0; i < DRUM_PARAM_COUNT; i++) {
		const Ref<ModulatedParameter> param = get_parameter(DRUM_PARAMS[i].name);
		engine->set_parameter(DRUM_PARAMS[i].name, param.is_valid() ? param->duplicate() : make_parameter(i, DRUM_PARAMS[i].def));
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

void SynthDrumConfiguration::set_preset(const Ref<SynthDrumPreset> &p_preset) {
	if (p_preset.is_null()) {
		return;
	}
	const Ref<SynthDrumConfigurationPrototype> source = p_preset->get_configuration();
	if (source.is_null()) {
		return;
	}
	model = source->model;
	// Fresh parameters: a preset drops earlier modulation.
	for (int i = 0; i < DRUM_PARAM_COUNT; i++) {
		set_parameter(DRUM_PARAMS[i].name, make_parameter(i, source->values[i]));
	}
	set_effect_chain(source->effects);
	notify_property_list_changed();
	emit_changed();
}

Ref<SynthDrumPreset> SynthDrumConfiguration::get_preset() const {
	return Ref<SynthDrumPreset>();
}

} // namespace godot
