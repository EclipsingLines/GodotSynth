#include "steiner_parker_filter.h"
#include <cmath>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>

namespace godot {
const char *SteinerParkerFilter::PARAM_DRIVE = "drive";

void SteinerParkerFilter::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_drive_parameter", "param"), &SteinerParkerFilter::set_drive_parameter);
	ClassDB::bind_method(D_METHOD("get_drive_parameter"), &SteinerParkerFilter::get_drive_parameter);
	ClassDB::bind_method(D_METHOD("set_drive_base_value", "value"), &SteinerParkerFilter::set_drive_base_value);
	ClassDB::bind_method(D_METHOD("get_drive_base_value"), &SteinerParkerFilter::get_drive_base_value);

	ClassDB::bind_method(D_METHOD("set_filter_type", "type"), &SteinerParkerFilter::set_filter_type);
	ClassDB::bind_method(D_METHOD("get_filter_type"), &SteinerParkerFilter::get_filter_type);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "filter_type", PROPERTY_HINT_ENUM, "Low Pass,High Pass,Band Pass,Notch"), "set_filter_type", "get_filter_type");

	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "drive_base_value", PROPERTY_HINT_RANGE, "0.0,1.0,0.01"),
			"set_drive_base_value", "get_drive_base_value");
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "drive_parameter", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
			"set_drive_parameter", "get_drive_parameter");
}

SteinerParkerFilter::SteinerParkerFilter() {
	Ref<ModulatedParameter> drive_mp = memnew(ModulatedParameter);
	drive_mp->set_base_value(0.0f);
	drive_mp->set_mod_min(0.0f);
	drive_mp->set_mod_max(1.0f);
	set_parameter(PARAM_DRIVE, drive_mp);
}

SteinerParkerFilter::~SteinerParkerFilter() {
	// Clean up resources
}

float SteinerParkerFilter::process_sample(float sample, const Ref<SynthNoteContext> &context) {
	if (!context.is_valid())
		return sample;

	// Get modulated drive value
	ModulatedParameter *drive_param = find_parameter(PARAM_DRIVE);
	const float drive = drive_param ? Math::clamp(drive_param->get_value(context), 0.0f, 1.0f) : 0.0f;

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
		glide.target[1] = 1.0f / (0.707f + 10.0f * resonance);
		glide.start(sample_rate);
	}
	glide.advance();
	const float g = glide.value[0];

	float input = filter_math::limit_input(sample);
	float k = glide.value[1];
	if (drive > 0.0f) {
		const float gain = 1.0f + drive * 5.0f;
		const float driven = input * gain;
		input = driven * filter_math::tanh_gain(driven) / gain;
		k += 2.0f * drive * (1.0f - filter_math::tanh_gain(band * (1.0f + drive * 2.0f)));
	}

	// Trapezoidal state variable filter.
	band = (s1 + g * (input - s2)) / (1.0f + g * (g + k));
	const float low = g * band + s2;
	s1 = 2.0f * band - s1;
	s2 = 2.0f * low - s2;

	// Select output based on filter type
	switch (get_filter_type()) {
		case FilterType::HIGHPASS:
			return input - k * band - low;
		case FilterType::BANDPASS:
			return band;
		case FilterType::NOTCH:
			return input - k * band;
		default:
			return low;
	}
}

void SteinerParkerFilter::note_start() {
	SynthAudioEffect::note_start();
	glide.reset();
	applied_rate = 0.0f;
}

void SteinerParkerFilter::reset() {
	s1 = s2 = band = 0.0f;
	glide.reset();
	applied_rate = 0.0f;
}

void SteinerParkerFilter::set_filter_type(int p_type) {
	ERR_FAIL_COND_MSG(p_type < FilterType::LOWPASS || p_type > FilterType::NOTCH, "SteinerParkerFilter: filter_type must be 0..3.");
	FilterEffect::set_filter_type(p_type);
}

int SteinerParkerFilter::get_filter_type() const {
	return FilterEffect::get_filter_type();
}

void SteinerParkerFilter::set_drive_parameter(const Ref<ModulatedParameter> &param) {
	set_parameter(PARAM_DRIVE, param);
}

Ref<ModulatedParameter> SteinerParkerFilter::get_drive_parameter() const {
	return get_parameter(PARAM_DRIVE);
}

void SteinerParkerFilter::set_drive_base_value(float p_value) {
	Ref<ModulatedParameter> param = get_parameter(PARAM_DRIVE);
	if (param.is_valid()) {
		param->set_base_value(Math::clamp(p_value, 0.0f, 1.0f));
	}
}

float SteinerParkerFilter::get_drive_base_value() const {
	Ref<ModulatedParameter> param = get_parameter(PARAM_DRIVE);
	return param.is_valid() ? param->get_base_value() : 0.0f;
}

Ref<SynthAudioEffect> SteinerParkerFilter::duplicate() const {
	Ref<SteinerParkerFilter> new_filter = memnew(SteinerParkerFilter);
	new_filter->set_filter_type(get_filter_type());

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
