#include "synth_audio_effect.h"
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {

void SynthAudioEffect::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_enabled", "enabled"), &SynthAudioEffect::set_enabled);
	ClassDB::bind_method(D_METHOD("is_enabled"), &SynthAudioEffect::is_enabled);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "enabled"), "set_enabled", "is_enabled");
	ClassDB::bind_method(D_METHOD("process_sample", "sample", "context"), &SynthAudioEffect::process_sample);
	ClassDB::bind_method(D_METHOD("reset"), &SynthAudioEffect::reset);
	ClassDB::bind_method(D_METHOD("get_tail_length"), &SynthAudioEffect::get_tail_length);

	ClassDB::bind_method(D_METHOD("set_parameter", "name", "param"), &SynthAudioEffect::set_parameter);
	ClassDB::bind_method(D_METHOD("get_parameter", "name"), static_cast<Ref<ModulatedParameter> (SynthAudioEffect::*)(const String &) const>(&SynthAudioEffect::get_parameter));
	ClassDB::bind_method(D_METHOD("get_parameters"), &SynthAudioEffect::get_parameters);
	ClassDB::bind_method(D_METHOD("add_parameter", "name", "param"), &SynthAudioEffect::add_parameter);
	ClassDB::bind_method(D_METHOD("set_sample_rate", "sample_rate"), &SynthAudioEffect::set_sample_rate);
	ClassDB::bind_method(D_METHOD("get_sample_rate"), &SynthAudioEffect::get_sample_rate);
	ClassDB::bind_method(D_METHOD("set_extra_parameters", "parameters"), &SynthAudioEffect::set_extra_parameters);
	ClassDB::bind_method(D_METHOD("get_extra_parameters"), &SynthAudioEffect::get_extra_parameters);
	ADD_PROPERTY(PropertyInfo(Variant::DICTIONARY, "extra_parameters", PROPERTY_HINT_NONE, "", PROPERTY_USAGE_NO_EDITOR), "set_extra_parameters", "get_extra_parameters");
}

void SynthAudioEffect::_notification(int p_what) {
	if (p_what == NOTIFICATION_POSTINITIALIZE) {
		const Array names = parameters.keys();
		for (int i = 0; i < names.size(); i++) {
			own_parameter_names.push_back(names[i]);
		}
	}
}

void SynthAudioEffect::set_extra_parameters(const Dictionary &p_parameters) {
	const Array names = p_parameters.keys();
	for (int i = 0; i < names.size(); i++) {
		set_parameter(names[i], p_parameters[names[i]]);
	}
}

Dictionary SynthAudioEffect::get_extra_parameters() const {
	Dictionary extra;
	const Array names = parameters.keys();
	for (int i = 0; i < names.size(); i++) {
		if (!own_parameter_names.has(names[i])) {
			extra[names[i]] = parameters[names[i]];
		}
	}
	return extra;
}

void SynthAudioEffect::set_sample_rate(float p_sample_rate) {
	if (p_sample_rate > 0.0f) {
		sample_rate = p_sample_rate;
	}
}

float SynthAudioEffect::get_sample_rate() const {
	return sample_rate;
}

void SynthAudioEffect::add_parameter(const String &p_name, const Ref<ModulatedParameter> &p_param) {
	parameters[p_name] = p_param;
	param_cache_count = 0;
	refresh_note_start_params();
	parameters_changed();
}

float SynthAudioEffect::get_parameter_limit(const char *p_name, float p_fallback) const {
	const Ref<ModulatedParameter> param = get_parameter(String(p_name));
	if (param.is_null()) {
		return p_fallback;
	}
	// get_value() clamps to mod_min first, so an inverted range returns mod_min.
	return MAX(param->get_mod_min(), param->get_mod_max());
}

float SynthAudioEffect::get_parameter_reach(const char *p_name, float p_fallback) const {
	const ModulatedParameter *param = find_parameter(p_name);
	if (!param) {
		return p_fallback;
	}
	if (param->get_mod_source_ptr()) {
		return MAX(param->get_mod_min(), param->get_mod_max());
	}
	return CLAMP(param->get_base_value(), param->get_mod_min(), param->get_mod_max());
}

float SynthAudioEffect::get_tail_value(const char *p_name, float p_fallback) const {
	const ModulatedParameter *param = find_parameter(p_name);
	if (!param) {
		return p_fallback;
	}
	const ModulationSource *source = param->get_mod_source_ptr();
	return source && source->follows_sound() ? get_parameter_reach(p_name, p_fallback) : param->get_held_value();
}

bool SynthAudioEffect::is_modulated(const char *p_name) const {
	const ModulatedParameter *param = find_parameter(p_name);
	return param && param->get_mod_source_ptr() != nullptr;
}

bool SynthAudioEffect::can_mute_output() const {
	return is_modulated("output_gain");
}

SynthAudioEffect::SynthAudioEffect() {
	// Initialize base audio effect
}

SynthAudioEffect::~SynthAudioEffect() {
	// Clean up resources
}

float SynthAudioEffect::process_sample(float sample, const Ref<SynthNoteContext> &context) {
	// Base implementation returns the original sample, to be overridden by derived classes
	return sample;
}

void SynthAudioEffect::reset() {
	// Base implementation does nothing, to be overridden by derived classes
}

void SynthAudioEffect::note_start() {
	for (const Ref<ModulatedParameter> &param : note_start_params) {
		param->reset_mod_source();
	}
}

void SynthAudioEffect::note_takeover() {
	for (const Ref<ModulatedParameter> &param : note_start_params) {
		param->end_note_values();
	}
}

void SynthAudioEffect::refresh_note_start_params() {
	note_start_params.clear();
	const Array values = parameters.values();
	for (int i = 0; i < values.size(); i++) {
		Ref<ModulatedParameter> param = values[i];
		if (param.is_valid()) {
			note_start_params.push_back(param);
		}
	}
}

bool SynthAudioEffect::is_stereo() const {
	return false;
}

void SynthAudioEffect::process_stereo(float &left, float &right, const Ref<SynthNoteContext> &context) {
	// Mono effects: process the mid signal and keep the side as it is.
	// EffectChain doesn't call this for them (it runs a copy per channel).
	float mid = 0.5f * (left + right);
	float side = 0.5f * (left - right);
	mid = process_sample(mid, context);
	left = mid + side;
	right = mid - side;
}

float SynthAudioEffect::get_tail_length() const {
	// Base implementation returns 0 (no tail)
	return 0.0f;
}

float SynthAudioEffect::get_echo_gap() const {
	return get_tail_length();
}

Ref<SynthAudioEffect> SynthAudioEffect::duplicate() const {
	// Base implementation - to be overridden by derived classes
	return nullptr;
}

void SynthAudioEffect::set_parameter(const String &name, const Ref<ModulatedParameter> &param) {
	if (param.is_valid()) {
		parameters[name] = param;
		param_cache_count = 0; // Main thread, before playback (see param_cache)
		refresh_note_start_params();
		parameters_changed();
	}
}

Ref<ModulatedParameter> SynthAudioEffect::get_parameter(const String &name) const {
	if (parameters.has(name)) {
		return parameters[name];
	}
	return Ref<ModulatedParameter>();
}

Ref<ModulatedParameter> SynthAudioEffect::get_parameter(const char *name) const {
	return Ref<ModulatedParameter>(find_parameter(name));
}

ModulatedParameter *SynthAudioEffect::find_parameter_uncached(const char *p_name) const {
	// First lookup of this name: go through the Dictionary once and remember
	// the result (a missing parameter is cached as null too).
	const Ref<ModulatedParameter> param = get_parameter(String(p_name));
	ModulatedParameter *found = param.is_valid() ? param.ptr() : nullptr;
	if (param_cache_count < PARAM_CACHE_SIZE) {
		param_cache[param_cache_count].key = p_name;
		param_cache[param_cache_count].param = found;
		param_cache_count++;
	}
	return found;
}

Dictionary SynthAudioEffect::get_parameters() const {
	return parameters;
}

} // namespace godot
