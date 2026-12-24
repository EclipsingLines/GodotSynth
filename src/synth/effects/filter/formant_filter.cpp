#include "formant_filter.h"
#include <cmath>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {
const char *FormantFilter::PARAM_VOWEL_POSITION = "vowel_position";

// Formant frequencies for vowels A, E, I, O, U (in Hz)
const float FormantFilter::formant_freqs[VOWEL_COUNT][3] = {
	{ 800.0f, 1150.0f, 2900.0f }, // A
	{ 350.0f, 2000.0f, 2800.0f }, // E
	{ 270.0f, 2140.0f, 2950.0f }, // I
	{ 450.0f, 800.0f, 2830.0f }, // O
	{ 325.0f, 700.0f, 2700.0f } // U
};

// Formant bandwidths for vowels A, E, I, O, U (in Hz)
const float FormantFilter::formant_bandwidths[VOWEL_COUNT][3] = {
	{ 80.0f, 90.0f, 120.0f }, // A
	{ 60.0f, 100.0f, 120.0f }, // E
	{ 60.0f, 90.0f, 100.0f }, // I
	{ 70.0f, 80.0f, 100.0f }, // O
	{ 50.0f, 60.0f, 170.0f } // U
};

void FormantFilter::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_vowel_position_parameter", "param"), &FormantFilter::set_vowel_position_parameter);
	ClassDB::bind_method(D_METHOD("get_vowel_position_parameter"), &FormantFilter::get_vowel_position_parameter);
	ClassDB::bind_method(D_METHOD("set_vowel_position_base_value", "value"), &FormantFilter::set_vowel_position_base_value);
	ClassDB::bind_method(D_METHOD("get_vowel_position_base_value"), &FormantFilter::get_vowel_position_base_value);

	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "vowel_position_base_value", PROPERTY_HINT_RANGE, "0.0,4.0,0.01"),
			"set_vowel_position_base_value", "get_vowel_position_base_value");
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "vowel_position_parameter", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
			"set_vowel_position_parameter", "get_vowel_position_parameter");
}

void FormantFilter::_validate_property(PropertyInfo &p_property) const {
	if (p_property.name == StringName("key_tracking")) {
		p_property.usage = PROPERTY_USAGE_NONE;
	}
}

FormantFilter::FormantFilter() {
	// Initialize vowel position parameter
	Ref<ModulatedParameter> vowel_mp = memnew(ModulatedParameter);
	vowel_mp->set_base_value(0.0f); // Default to vowel A
	vowel_mp->set_mod_min(0.0f);
	vowel_mp->set_mod_max(4.0f);
	set_parameter(PARAM_VOWEL_POSITION, vowel_mp);

	// Initialize with the current (default) sample rate
	update_from_base_value();
}

FormantFilter::~FormantFilter() {
	// Clean up resources
}

void FormantFilter::update_coefficients(float vowel_pos) {
	applied_vowel = vowel_pos;

	// Determine which vowels to interpolate between. The index is limited before
	// the blend is taken from it, so that position 4 is all U.
	const int vowel_idx = Math::clamp(static_cast<int>(vowel_pos), 0, VOWEL_COUNT - 2);
	const float t = vowel_pos - vowel_idx; // Interpolation factor

	// For each formant band
	for (int i = 0; i < 3; i++) {
		// Interpolate frequency and bandwidth
		float freq = formant_freqs[vowel_idx][i] * (1.0f - t) + formant_freqs[vowel_idx + 1][i] * t;
		const float bandwidth = formant_bandwidths[vowel_idx][i] * (1.0f - t) + formant_bandwidths[vowel_idx + 1][i] * t;
		freq = MIN(freq, 0.45f * sample_rate);

		// Convert to angular frequency
		const float omega = 2.0f * static_cast<float>(Math::PI) * freq / sample_rate;

		// 1 / Q for this bandwidth; the same response as the usual band-pass biquad
		glide.target[2 * i] = std::tan(0.5f * omega);
		glide.target[2 * i + 1] = 2.0f * Math::sinh(Math::log(2.0f) / 2.0f * bandwidth / freq * omega / Math::sin(omega));
	}
	glide.start(sample_rate);
}

void FormantFilter::update_from_base_value() {
	float vowel_pos = 0.0f;
	ModulatedParameter *vowel_param = find_parameter(PARAM_VOWEL_POSITION);
	if (vowel_param) {
		vowel_pos = Math::clamp(vowel_param->get_base_value(), 0.0f, 4.0f);
	}
	update_coefficients(vowel_pos);
}

float FormantFilter::process_sample(float sample, const Ref<SynthNoteContext> &context) {
	if (!context.is_valid())
		return sample;

	// Get vowel position from parameter if available
	ModulatedParameter *vowel_param = find_parameter(PARAM_VOWEL_POSITION);
	if (vowel_param) {
		const float vowel_pos = Math::clamp(vowel_param->get_value(context), 0.0f, 4.0f);
		if (vowel_pos != applied_vowel) {
			update_coefficients(vowel_pos);
		}
	}

	const float input = filter_math::limit_input(sample);
	if (glide.advance()) {
		for (int j = 0; j < 3; j++) {
			bands[j].set(glide.value[2 * j], glide.value[2 * j + 1]);
		}
	}
	float output = 0.0f;

	// Process through each formant band
	for (int j = 0; j < 3; j++) {
		float bandpass = 0.0f;
		float lowpass = 0.0f;
		bands[j].tick(input, bandpass, lowpass);

		// Sum the output (with different gains for each formant)
		const float gain = (j == 0) ? 1.0f : ((j == 1) ? 0.8f : 0.6f);
		output += glide.value[2 * j + 1] * bandpass * gain;
	}

	// Apply overall gain adjustment
	output *= 0.5f;

	return output;
}

void FormantFilter::note_start() {
	SynthAudioEffect::note_start();
	glide.reset();
	applied_vowel = -1.0f;
}

void FormantFilter::reset() {
	// Reset all filter states
	for (int i = 0; i < 3; i++) {
		bands[i].reset();
	}
	glide.reset();
	// The coefficients are state too: a NaN vowel position stays in them. No
	// allocation, so this is safe on the audio thread.
	update_from_base_value();
}

void FormantFilter::set_sample_rate(float p_sample_rate) {
	FilterEffect::set_sample_rate(p_sample_rate);
	reset();
}

void FormantFilter::set_vowel_position_parameter(const Ref<ModulatedParameter> &param) {
	if (param.is_valid()) {
		set_parameter(PARAM_VOWEL_POSITION, param);
	}
}

Ref<ModulatedParameter> FormantFilter::get_vowel_position_parameter() const {
	return get_parameter(PARAM_VOWEL_POSITION);
}

void FormantFilter::set_vowel_position_base_value(float p_value) {
	Ref<ModulatedParameter> param = get_parameter(PARAM_VOWEL_POSITION);
	if (param.is_valid()) {
		param->set_base_value(Math::clamp(p_value, 0.0f, 4.0f));
	}
}

float FormantFilter::get_vowel_position_base_value() const {
	Ref<ModulatedParameter> param = get_parameter(PARAM_VOWEL_POSITION);
	return param.is_valid() ? param->get_base_value() : 0.0f;
}

Ref<SynthAudioEffect> FormantFilter::duplicate() const {
	Ref<FormantFilter> new_filter = memnew(FormantFilter);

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

	// Also recomputes the coefficients from the copied vowel position
	new_filter->set_key_tracking(get_key_tracking());
	new_filter->set_sample_rate(sample_rate);

	return new_filter;
}

} // namespace godot
