#include "moog_filter.h"
#include <cmath>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {
const char *MoogFilter::PARAM_OVERSAMPLING = "oversampling";

void MoogFilter::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_oversampling_parameter", "param"), &MoogFilter::set_oversampling_parameter);
	ClassDB::bind_method(D_METHOD("get_oversampling_parameter"), &MoogFilter::get_oversampling_parameter);
	ClassDB::bind_method(D_METHOD("set_oversampling_base_value", "value"), &MoogFilter::set_oversampling_base_value);
	ClassDB::bind_method(D_METHOD("get_oversampling_base_value"), &MoogFilter::get_oversampling_base_value);

	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "oversampling_base_value", PROPERTY_HINT_RANGE, "1,4,1"),
			"set_oversampling_base_value", "get_oversampling_base_value");
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "oversampling_parameter", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
			"set_oversampling_parameter", "get_oversampling_parameter");
}

MoogFilter::MoogFilter() {
	// Set filter type to low pass by default
	set_filter_type(FilterType::LOWPASS);

	// Initialize oversampling parameter
	Ref<ModulatedParameter> oversampling_mp = memnew(ModulatedParameter);
	oversampling_mp->set_base_value(2.0f); // Default to 2x oversampling
	oversampling_mp->set_mod_min(1.0f);
	oversampling_mp->set_mod_max(4.0f);
	set_parameter(PARAM_OVERSAMPLING, oversampling_mp);
}

MoogFilter::~MoogFilter() {
	// Clean up resources
}

float MoogFilter::process_sample(float sample, const Ref<SynthNoteContext> &context) {
	if (!context.is_valid()) {
		return sample;
	}

	// Get modulated parameter values
	float cutoff = 1000.0f;
	float resonance = 0.0f;
	int oversampling = 2;

	ModulatedParameter *cutoff_param = find_parameter(PARAM_CUTOFF);
	if (cutoff_param) {
		cutoff = read_cutoff(cutoff_param, context);
	}

	ModulatedParameter *res_param = find_parameter(PARAM_RESONANCE);
	if (res_param) {
		resonance = Math::clamp(res_param->get_value(context), 0.0f, 1.0f);
	}

	ModulatedParameter *oversampling_param = find_parameter(PARAM_OVERSAMPLING);
	if (oversampling_param) {
		oversampling = static_cast<int>(Math::round(oversampling_param->get_value(context)));
		oversampling = Math::clamp(oversampling, 1, 4);
	}

	if (cutoff != applied_cutoff || resonance != applied_resonance || oversampling != applied_oversampling || sample_rate != applied_rate) {
		applied_cutoff = cutoff;
		applied_resonance = resonance;
		applied_oversampling = oversampling;
		applied_rate = sample_rate;
		// The cutoff limits follow the voice's rate, the tuning the internal one.
		const float limited = Math::clamp(cutoff, 20.0f, MIN(20000.0f, 0.49f * sample_rate));
		const float g = filter_math::prewarp(limited, sample_rate * oversampling);
		glide.target[0] = g / (1.0f + g);
		glide.target[1] = 4.2f * resonance;
		glide.start(sample_rate);
	}
	glide.advance();
	const float G = glide.value[0];
	const float k = glide.value[1];

	const float input = filter_math::limit_input(sample);
	const float input_step = (input - previous_input) / oversampling;
	const float G2 = G * G;
	const float loop = 1.0f / (1.0f + k * G2 * G2);
	float output = 0.0f;
	for (int j = 0; j < oversampling; j++) {
		// What the fourth stage puts out for a zero input, from the states alone.
		const float held = (1.0f - G) * (G2 * G * stage[0] + G2 * stage[1] + G * stage[2] + stage[3]);
		// The ladder input with the feedback solved, soft clipped at 2.
		const float in = (previous_input + input_step * (j + 1)) * (1.0f + k);
		float u = (in - k * held) * loop;
		u *= filter_math::tanh_gain(0.5f * u);

		for (int i = 0; i < 4; i++) {
			const float v = (u - stage[i]) * G;
			u = v + stage[i];
			stage[i] = u + v;
		}
		output = u;
	}
	previous_input = input;

	return output;
}

void MoogFilter::note_start() {
	SynthAudioEffect::note_start();
	glide.reset();
	applied_rate = 0.0f;
}

void MoogFilter::reset() {
	for (int i = 0; i < 4; i++) {
		stage[i] = 0.0f;
	}
	previous_input = 0.0f;
	glide.reset();
	applied_rate = 0.0f;
}

void MoogFilter::set_oversampling_parameter(const Ref<ModulatedParameter> &param) {
	if (param.is_valid()) {
		set_parameter(PARAM_OVERSAMPLING, param);
	}
}

Ref<ModulatedParameter> MoogFilter::get_oversampling_parameter() const {
	return get_parameter(PARAM_OVERSAMPLING);
}

void MoogFilter::set_oversampling_base_value(float p_value) {
	Ref<ModulatedParameter> param = get_parameter(PARAM_OVERSAMPLING);
	if (param.is_valid()) {
		param->set_base_value(Math::clamp(p_value, 1.0f, 4.0f));
	}
}

float MoogFilter::get_oversampling_base_value() const {
	Ref<ModulatedParameter> param = get_parameter(PARAM_OVERSAMPLING);
	return param.is_valid() ? param->get_base_value() : 2.0f;
}

Ref<SynthAudioEffect> MoogFilter::duplicate() const {
	Ref<MoogFilter> new_filter = memnew(MoogFilter);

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
