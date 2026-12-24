#include "state_variable_filter.h"
#include <godot_cpp/core/math.hpp>

namespace godot {

void StateVariableFilter::_bind_methods() {
	// No additional methods needed
}

StateVariableFilter::StateVariableFilter() {
}

StateVariableFilter::~StateVariableFilter() {
	// Clean up resources
}

float StateVariableFilter::process_sample(float sample, const Ref<SynthNoteContext> &context) {
	if (!context.is_valid())
		return sample;

	// Get modulated parameter values
	float cutoff = 1000.0f;
	float resonance = 0.0f;

	ModulatedParameter *cutoff_param = find_parameter(PARAM_CUTOFF);
	if (cutoff_param) {
		cutoff = read_cutoff(cutoff_param, context);
	}

	ModulatedParameter *res_param = find_parameter(PARAM_RESONANCE);
	if (res_param) {
		resonance = Math::clamp(res_param->get_value(context), 0.0f, 1.0f);
	}

	if (cutoff != applied_cutoff || resonance != applied_resonance || sample_rate != applied_rate) {
		applied_cutoff = cutoff;
		applied_resonance = resonance;
		applied_rate = sample_rate;
		glide.target[0] = filter_math::prewarp(cutoff, sample_rate);
		glide.target[1] = 1.0f / (Q_MIN + Q_RANGE * resonance);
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

	// Select output based on filter type
	switch (get_filter_type()) {
		case FilterType::HIGHPASS:
			return input - damping * bandpass - lowpass;
		case FilterType::BANDPASS:
			return bandpass;
		case FilterType::NOTCH:
			return input - damping * bandpass;
		default:
			return lowpass;
	}
}

void StateVariableFilter::note_start() {
	SynthAudioEffect::note_start();
	glide.reset();
	applied_rate = 0.0f;
}

void StateVariableFilter::reset() {
	core.reset();
	glide.reset();
	applied_rate = 0.0f;
}

Ref<SynthAudioEffect> StateVariableFilter::duplicate() const {
	Ref<StateVariableFilter> new_filter = memnew(StateVariableFilter);
	
	// Copy filter type
	new_filter->set_filter_type(get_filter_type());
	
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
