#include "notch_filter.h"
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {

void NotchFilter::_bind_methods() {
	// Bind methods and properties specific to NotchFilter
	ClassDB::bind_method(D_METHOD("set_bandwidth_base_value", "value"), &NotchFilter::set_bandwidth_base_value);
	ClassDB::bind_method(D_METHOD("get_bandwidth_base_value"), &NotchFilter::get_bandwidth_base_value);

	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "bandwidth", PROPERTY_HINT_RANGE, "0.1,1,0.01"),
			"set_bandwidth_base_value", "get_bandwidth_base_value");
	ClassDB::bind_method(D_METHOD("set_bandwidth_parameter", "param"), &NotchFilter::set_bandwidth_parameter);
	ClassDB::bind_method(D_METHOD("get_bandwidth_parameter"), &NotchFilter::get_bandwidth_parameter);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "bandwidth_parameter", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
			"set_bandwidth_parameter", "get_bandwidth_parameter");
}

NotchFilter::NotchFilter() {
	// Create default bandwidth parameter
	Ref<ModulatedParameter> bandwidth_param = memnew(ModulatedParameter);
	bandwidth_param->set_base_value(0.5f); // Default bandwidth
	bandwidth_param->set_mod_min(0.1f); // Narrow notch
	bandwidth_param->set_mod_max(2.0f); // Wide notch
	set_parameter(PARAM_BANDWIDTH, bandwidth_param);

	// Set default filter type to notch
	set_filter_type(NOTCH);
}

NotchFilter::~NotchFilter() {
	// Cleanup if needed
}

float NotchFilter::process_sample(float sample, const Ref<SynthNoteContext> &context) {
	if (!context.is_valid())
		return sample;

	// Get parameter values
	float cutoff = 1000.0f;
	float resonance = 0.0f;
	float bandwidth = 0.5f;

	ModulatedParameter *cutoff_param = find_parameter(PARAM_CUTOFF);
	if (cutoff_param) {
		cutoff = read_cutoff(cutoff_param, context);
	}

	ModulatedParameter *resonance_param = find_parameter(PARAM_RESONANCE);
	if (resonance_param) {
		resonance = Math::clamp(resonance_param->get_value(context), 0.0f, 1.0f);
	}

	ModulatedParameter *bandwidth_param = find_parameter(PARAM_BANDWIDTH);
	if (bandwidth_param) {
		bandwidth = Math::clamp(bandwidth_param->get_value(context), 0.01f, 100.0f);
	}

	if (cutoff != applied_cutoff || resonance != applied_resonance || bandwidth != applied_bandwidth || sample_rate != applied_rate) {
		applied_cutoff = cutoff;
		applied_resonance = resonance;
		applied_bandwidth = bandwidth;
		applied_rate = sample_rate;
		glide.target[0] = filter_math::prewarp(cutoff, sample_rate);
		glide.target[1] = 2.0f * bandwidth / (1.0f + 9.0f * resonance);
		glide.start(sample_rate);
	}
	if (glide.advance()) {
		core.set(glide.value[0], glide.value[1]);
	}
	const float damping = glide.value[1];

	const float input = filter_math::limit_input(sample);
	float bandpass = 0.0f;
	float lowpass = 0.0f;
	core.tick(input, bandpass, lowpass);
	return input - damping * bandpass;
}

Ref<SynthAudioEffect> NotchFilter::duplicate() const {
	Ref<NotchFilter> new_filter = memnew(NotchFilter);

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

// Parameter accessors
void NotchFilter::set_bandwidth_parameter(const Ref<ModulatedParameter> &param) {
	if (param.is_valid()) {
		set_parameter(PARAM_BANDWIDTH, param);
	}
}

Ref<ModulatedParameter> NotchFilter::get_bandwidth_parameter() const {
	return get_parameter(PARAM_BANDWIDTH);
}

void NotchFilter::set_bandwidth_base_value(float p_value) {
	Ref<ModulatedParameter> param = get_parameter(PARAM_BANDWIDTH);
	if (param.is_valid()) {
		param->set_base_value(Math::clamp(p_value, 0.0f, 1.0f));
	}
}

float NotchFilter::get_bandwidth_base_value() const {
	Ref<ModulatedParameter> param = get_parameter(PARAM_BANDWIDTH);
	return param.is_valid() ? param->get_base_value() : 0.5f;
}

} // namespace godot
