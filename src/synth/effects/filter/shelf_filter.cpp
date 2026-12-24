#include "shelf_filter.h"
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>

namespace godot {

void ShelfFilter::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_low_shelf"), &ShelfFilter::set_low_shelf);
	ClassDB::bind_method(D_METHOD("set_high_shelf"), &ShelfFilter::set_high_shelf);
	ClassDB::bind_method(D_METHOD("is_low_shelf"), &ShelfFilter::is_low_shelf);
	ClassDB::bind_method(D_METHOD("set_shelf_type", "type"), &ShelfFilter::set_shelf_type);
	ClassDB::bind_method(D_METHOD("get_shelf_type"), &ShelfFilter::get_shelf_type);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "shelf_type", PROPERTY_HINT_ENUM, "Low Shelf,High Shelf"), "set_shelf_type", "get_shelf_type");
}

ShelfFilter::ShelfFilter() {
	// Default to low shelf
	set_filter_type(FilterType::LOWSHELF);
}

ShelfFilter::~ShelfFilter() {
	// Clean up resources
}

void ShelfFilter::update_coefficients() {
	// The amplitude at the cutoff; the shelf itself is at A * A.
	const float A = std::pow(10.0f, Math::clamp(applied_gain, -96.0f, 96.0f) / 40.0f);
	const float k = 1.0f / (Q_MIN + Q_RANGE * applied_resonance);
	float g = filter_math::prewarp(applied_cutoff, applied_rate);
	float m0, m1, m2;
	if (applied_type == FilterType::LOWSHELF) {
		g /= std::sqrt(A);
		m0 = 1.0f;
		m1 = k * (A - 1.0f);
		m2 = A * A - 1.0f;
	} else {
		g *= std::sqrt(A);
		m0 = A * A;
		m1 = k * (1.0f - A) * A;
		m2 = 1.0f - A * A;
	}
	const float target[5] = { g, k, m0, m1, m2 };
	for (int i = 0; i < 5; i++) {
		glide.target[i] = target[i];
	}
	glide.start(applied_rate);
}

float ShelfFilter::process_sample(float sample, const Ref<SynthNoteContext> &context) {
	if (!context.is_valid())
		return sample;

	// Get parameter values
	float cutoff = 1000.0f;
	float resonance = 0.0f;
	float gain_db = 0.0f;

	ModulatedParameter *cutoff_param = find_parameter(PARAM_CUTOFF);
	if (cutoff_param) {
		cutoff = read_cutoff(cutoff_param, context);
	}

	ModulatedParameter *resonance_param = find_parameter(PARAM_RESONANCE);
	if (resonance_param) {
		resonance = Math::clamp(resonance_param->get_value(context), 0.0f, 1.0f);
	}

	ModulatedParameter *gain_param = find_parameter(PARAM_GAIN);
	if (gain_param) {
		gain_db = gain_param->get_value(context);
	}

	const int type = get_filter_type();
	if (cutoff != applied_cutoff || resonance != applied_resonance || gain_db != applied_gain || sample_rate != applied_rate || type != applied_type) {
		applied_cutoff = cutoff;
		applied_resonance = resonance;
		applied_gain = gain_db;
		applied_rate = sample_rate;
		applied_type = type;
		update_coefficients();
	}
	if (glide.advance()) {
		core.set(glide.value[0], glide.value[1]);
	}

	const float input = filter_math::limit_input(sample);
	float bandpass = 0.0f;
	float lowpass = 0.0f;
	core.tick(input, bandpass, lowpass);
	return glide.value[2] * input + glide.value[3] * bandpass + glide.value[4] * lowpass;
}

void ShelfFilter::note_start() {
	SynthAudioEffect::note_start();
	glide.reset();
	applied_rate = 0.0f;
}

void ShelfFilter::reset() {
	core.reset();
	glide.reset();
	applied_rate = 0.0f;
}

void ShelfFilter::set_low_shelf() {
	set_filter_type(FilterType::LOWSHELF);
}

void ShelfFilter::set_high_shelf() {
	set_filter_type(FilterType::HIGHSHELF);
}

bool ShelfFilter::is_low_shelf() const {
	return get_filter_type() == FilterType::LOWSHELF;
}

void ShelfFilter::set_shelf_type(int p_type) {
	ERR_FAIL_COND_MSG(p_type != 0 && p_type != 1, "ShelfFilter: shelf_type must be 0 (low) or 1 (high).");
	set_filter_type(p_type == 1 ? FilterType::HIGHSHELF : FilterType::LOWSHELF);
}

int ShelfFilter::get_shelf_type() const {
	return is_low_shelf() ? 0 : 1;
}

Ref<SynthAudioEffect> ShelfFilter::duplicate() const {
	Ref<ShelfFilter> new_filter = memnew(ShelfFilter);
	
	// Copy filter type (low shelf or high shelf)
	if (is_low_shelf()) {
		new_filter->set_low_shelf();
	} else {
		new_filter->set_high_shelf();
	}
	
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
