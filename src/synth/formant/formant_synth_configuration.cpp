#include "formant_synth_configuration.h"
#include "../effects/effect_chain.h"
#include "../mod/adsr/adsr.h"
#include "formant_synth_preset.h"
#include <godot_cpp/core/class_db.hpp>

namespace godot {

void SynthFormantConfiguration::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_singers", "count"), &SynthFormantConfiguration::set_singers);
	ClassDB::bind_method(D_METHOD("get_singers"), &SynthFormantConfiguration::get_singers);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "singers", PROPERTY_HINT_RANGE, "1,6,1"), "set_singers", "get_singers");

	ClassDB::bind_method(D_METHOD("set_base_value", "index", "value"), &SynthFormantConfiguration::set_base_value);
	ClassDB::bind_method(D_METHOD("get_base_value", "index"), &SynthFormantConfiguration::get_base_value);
	ClassDB::bind_method(D_METHOD("set_modulation", "index", "param"), &SynthFormantConfiguration::set_modulation);
	ClassDB::bind_method(D_METHOD("get_modulation", "index"), &SynthFormantConfiguration::get_modulation);
	// Base values come first: on load, the saved ModulatedParameter then wins.
	for (int i = 0; i < FORMANT_PARAM_COUNT; i++) {
		ClassDB::add_property(get_class_static(),
				PropertyInfo(Variant::FLOAT, FORMANT_PARAMS[i].name, PROPERTY_HINT_RANGE, FORMANT_PARAMS[i].hint),
				"set_base_value", "get_base_value", i);
	}
	for (int i = 0; i < FORMANT_PARAM_COUNT; i++) {
		ClassDB::add_property(get_class_static(),
				PropertyInfo(Variant::OBJECT, String(FORMANT_PARAMS[i].name) + "_modulation", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
				"set_modulation", "get_modulation", i);
	}

	ClassDB::bind_method(D_METHOD("set_effect_chain", "chain"), &SynthFormantConfiguration::set_voice_effect_chain);
	ClassDB::bind_method(D_METHOD("get_effect_chain"), &SynthFormantConfiguration::get_voice_effect_chain);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "effect_chain", PROPERTY_HINT_RESOURCE_TYPE, "EffectChain"), "set_effect_chain", "get_effect_chain");

	ClassDB::bind_method(D_METHOD("set_preset", "preset"), &SynthFormantConfiguration::set_preset);
	ClassDB::bind_method(D_METHOD("get_preset"), &SynthFormantConfiguration::get_preset);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "preset", PROPERTY_HINT_RESOURCE_TYPE, "SynthFormantPreset"), "set_preset", "get_preset");
}

SynthFormantConfiguration::SynthFormantConfiguration() {
	// All of them from the start: AudioSynthPlayer.set_parameter() only keeps a
	// value in a parameter the configuration has.
	for (int i = 0; i < FORMANT_PARAM_COUNT; i++) {
		set_parameter(FORMANT_PARAMS[i].name, make_parameter(i, FORMANT_PARAMS[i].def));
	}
	set_parameter(FORMANT_PARAMS[FORMANT_AMPLITUDE].name,
			make_enveloped(SynthFormantConfigurationPrototype::envelope(0.03f, 0.1f, 1.0f, 0.15f)));
}

SynthFormantConfiguration::~SynthFormantConfiguration() {
}

void SynthFormantConfiguration::set_singers(int p_count) {
	singers = CLAMP(p_count, 1, SynthFormantEngine::MAX_SINGERS);
	emit_changed();
}

Ref<ModulatedParameter> SynthFormantConfiguration::make_parameter(int p_index, float p_value) {
	Ref<ModulatedParameter> param = memnew(ModulatedParameter);
	param->set_mod_min(FORMANT_PARAMS[p_index].min);
	param->set_mod_max(FORMANT_PARAMS[p_index].max);
	param->set_base_value(p_value);
	return param;
}

Ref<ModulatedParameter> SynthFormantConfiguration::make_enveloped(const Ref<ModulationSource> &p_source) {
	Ref<ModulatedParameter> param = make_parameter(FORMANT_AMPLITUDE, FORMANT_PARAMS[FORMANT_AMPLITUDE].def); // Not used by an absolute source.
	param->set_mod_type(MODULATION_ABSOLUTE);
	param->set_mod_amount(1.0f);
	param->set_mod_source(p_source);
	return param;
}

void SynthFormantConfiguration::set_base_value(int p_index, float p_value) {
	ERR_FAIL_INDEX(p_index, FORMANT_PARAM_COUNT);
	const Ref<ModulatedParameter> param = get_parameter(FORMANT_PARAMS[p_index].name);
	if (param.is_valid()) {
		param->set_base_value(p_value);
	} else {
		set_parameter(FORMANT_PARAMS[p_index].name, make_parameter(p_index, p_value));
	}
}

float SynthFormantConfiguration::get_base_value(int p_index) const {
	ERR_FAIL_INDEX_V(p_index, FORMANT_PARAM_COUNT, 0.0f);
	const Ref<ModulatedParameter> param = get_parameter(FORMANT_PARAMS[p_index].name);
	return param.is_valid() ? param->get_base_value() : FORMANT_PARAMS[p_index].def;
}

void SynthFormantConfiguration::set_modulation(int p_index, const Ref<ModulatedParameter> &p_param) {
	ERR_FAIL_INDEX(p_index, FORMANT_PARAM_COUNT);
	if (p_param.is_valid()) {
		set_parameter(FORMANT_PARAMS[p_index].name, p_param);
	}
}

Ref<ModulatedParameter> SynthFormantConfiguration::get_modulation(int p_index) const {
	ERR_FAIL_INDEX_V(p_index, FORMANT_PARAM_COUNT, Ref<ModulatedParameter>());
	return get_parameter(FORMANT_PARAMS[p_index].name);
}

Ref<AudioStreamGeneratorEngine> SynthFormantConfiguration::create_engine() const {
	Ref<SynthFormantEngine> engine = memnew(SynthFormantEngine);
	engine->set_singers(singers);
	engine->set_mod_update_rate(get_mod_update_rate());
	engine->set_reset_phase_on_note(get_reset_phase_on_note());

	// Every parameter exists on the engine, so controls like "vowel" resolve.
	for (int i = 0; i < FORMANT_PARAM_COUNT; i++) {
		const Ref<ModulatedParameter> param = get_parameter(FORMANT_PARAMS[i].name);
		engine->set_parameter(FORMANT_PARAMS[i].name, param.is_valid() ? param->duplicate() : make_parameter(i, FORMANT_PARAMS[i].def));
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

void SynthFormantConfiguration::set_preset(const Ref<SynthFormantPreset> &p_preset) {
	if (p_preset.is_null()) {
		return;
	}
	const Ref<SynthFormantConfigurationPrototype> source = p_preset->get_configuration();
	if (source.is_null()) {
		return;
	}
	singers = source->singers;
	// Fresh parameters: a preset drops earlier modulation.
	for (int i = 0; i < FORMANT_PARAM_COUNT; i++) {
		Ref<ModulatedParameter> param;
		if (i == FORMANT_AMPLITUDE && source->sources[i].is_valid()) {
			param = make_enveloped(source->sources[i]);
		} else {
			param = make_parameter(i, source->values[i]);
			if (source->sources[i].is_valid()) {
				param->set_mod_source(source->sources[i]);
				param->set_mod_amount(source->amounts[i]);
			}
		}
		set_parameter(FORMANT_PARAMS[i].name, param);
	}
	set_effect_chain(source->effects);
	notify_property_list_changed();
	emit_changed();
}

Ref<SynthFormantPreset> SynthFormantConfiguration::get_preset() const {
	return Ref<SynthFormantPreset>();
}

} // namespace godot
