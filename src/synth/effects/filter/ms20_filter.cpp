#include "ms20_filter.h"
#include <cmath>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {
const char *MS20Filter::PARAM_SATURATION = "saturation";

void MS20Filter::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_saturation_parameter", "param"), &MS20Filter::set_saturation_parameter);
	ClassDB::bind_method(D_METHOD("get_saturation_parameter"), &MS20Filter::get_saturation_parameter);
	ClassDB::bind_method(D_METHOD("set_saturation_base_value", "value"), &MS20Filter::set_saturation_base_value);
	ClassDB::bind_method(D_METHOD("get_saturation_base_value"), &MS20Filter::get_saturation_base_value);

	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "saturation_base_value", PROPERTY_HINT_RANGE, "0.0,1.0,0.01"),
			"set_saturation_base_value", "get_saturation_base_value");
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "saturation_parameter", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
			"set_saturation_parameter", "get_saturation_parameter");
}

MS20Filter::MS20Filter() {
	// Initialize saturation parameter
	Ref<ModulatedParameter> saturation_mp = memnew(ModulatedParameter);
	saturation_mp->set_base_value(0.5f); // Default to 0.5
	saturation_mp->set_mod_min(0.0f);
	saturation_mp->set_mod_max(1.0f);
	set_parameter(PARAM_SATURATION, saturation_mp);
}

MS20Filter::~MS20Filter() {
	// Clean up resources
}

float MS20Filter::saturate(float x, float p_saturation) const {
	// Soft clipping function
	if (p_saturation < 0.0001f)
		return x;
	return Math::tanh(x * p_saturation) / p_saturation;
}

float MS20Filter::process_sample(float sample, const Ref<SynthNoteContext> &context) {
	if (!context.is_valid()) {
		return sample;
	}

	// Get modulated parameter values
	float cutoff = 1000.0f;
	float resonance = 0.0f;
	float saturation = 0.5f;

	ModulatedParameter *cutoff_param = find_parameter(PARAM_CUTOFF);
	if (cutoff_param) {
		cutoff = read_cutoff(cutoff_param, context);
	}

	ModulatedParameter *res_param = find_parameter(PARAM_RESONANCE);
	if (res_param) {
		resonance = Math::clamp(res_param->get_value(context), 0.0f, 1.0f);
	}

	ModulatedParameter *saturation_param = find_parameter(PARAM_SATURATION);
	if (saturation_param) {
		saturation = Math::clamp(saturation_param->get_value(context), 0.0f, 1.0f);
	}

	if (cutoff != applied_cutoff || resonance != applied_resonance || sample_rate != applied_rate) {
		applied_cutoff = cutoff;
		applied_resonance = resonance;
		applied_rate = sample_rate;
		glide.target[0] = filter_math::prewarp(cutoff, sample_rate);
		// The passive filter is damped by 2 (Q = 0.5); the feedback takes that
		// down to 1.414 * (1 - resonance / 0.95).
		glide.target[1] = 2.0f - static_cast<float>(Math::SQRT2) * (1.0f - resonance / 0.95f);
		glide.start(sample_rate);
	}
	glide.advance();
	const float g = glide.value[0];
	const float feedback = glide.value[1];

	const float input = filter_math::limit_input(saturate(sample, saturation));

	// Trapezoidal state variable filter with the damping 2 - feedback * clip,
	// solved without delay; the clipper's gain comes from the last sample.
	const float clip = filter_math::tanh_gain(band);
	band = (s1 + g * (input - s2)) / (1.0f + g * (g + 2.0f - feedback * clip));
	const float low = g * band + s2;
	s1 = 2.0f * band - s1;
	s2 = 2.0f * low - s2;

	return low;
}

void MS20Filter::note_start() {
	SynthAudioEffect::note_start();
	glide.reset();
	applied_rate = 0.0f;
}

void MS20Filter::reset() {
	s1 = s2 = band = 0.0f;
	glide.reset();
	applied_rate = 0.0f;
}

void MS20Filter::set_saturation_parameter(const Ref<ModulatedParameter> &param) {
	if (param.is_valid()) {
		set_parameter(PARAM_SATURATION, param);
	}
}

Ref<ModulatedParameter> MS20Filter::get_saturation_parameter() const {
	return get_parameter(PARAM_SATURATION);
}

void MS20Filter::set_saturation_base_value(float p_value) {
	Ref<ModulatedParameter> param = get_parameter(PARAM_SATURATION);
	if (param.is_valid()) {
		param->set_base_value(Math::clamp(p_value, 0.0f, 1.0f));
	}
}

float MS20Filter::get_saturation_base_value() const {
	Ref<ModulatedParameter> param = get_parameter(PARAM_SATURATION);
	return param.is_valid() ? param->get_base_value() : 0.5f;
}

Ref<SynthAudioEffect> MS20Filter::duplicate() const {
	Ref<MS20Filter> new_filter = memnew(MS20Filter);

	// Copy parameters
	Dictionary params = get_parameters();
	Array param_names = params.keys();
	for (int i = 0; i < param_names.size(); i++) {
		String name = param_names[i];
		Ref<ModulatedParameter> param = params[name];
		if (param.is_valid()) {
			new_filter->set_parameter(name, param->duplicate());
		}
	}

	new_filter->set_key_tracking(get_key_tracking());
	new_filter->set_sample_rate(sample_rate);

	return new_filter;
}

} // namespace godot
