#include "comb_filter_delay.h"
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {

// Define parameter name constants
const char *CombFilterDelay::PARAM_DELAY_TIME = "delay_time";
const char *CombFilterDelay::PARAM_FEEDBACK = "feedback";
const char *CombFilterDelay::PARAM_MIX = "mix";
const char *CombFilterDelay::PARAM_RESONANCE = "resonance";
const char *CombFilterDelay::PARAM_POLARITY = "polarity";

void CombFilterDelay::_bind_methods() {
	// Bind parameter accessors
	ClassDB::bind_method(D_METHOD("set_resonance_base_value", "value"), &CombFilterDelay::set_resonance_base_value);
	ClassDB::bind_method(D_METHOD("get_resonance_base_value"), &CombFilterDelay::get_resonance_base_value);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "resonance", PROPERTY_HINT_RANGE, "0,0.99,0.01"),
			"set_resonance_base_value", "get_resonance_base_value");
	ClassDB::bind_method(D_METHOD("set_resonance_parameter", "param"), &CombFilterDelay::set_resonance_parameter);
	ClassDB::bind_method(D_METHOD("get_resonance_parameter"), &CombFilterDelay::get_resonance_parameter);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "resonance_parameter", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
			"set_resonance_parameter", "get_resonance_parameter");

	ClassDB::bind_method(D_METHOD("set_polarity_base_value", "value"), &CombFilterDelay::set_polarity_base_value);
	ClassDB::bind_method(D_METHOD("get_polarity_base_value"), &CombFilterDelay::get_polarity_base_value);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "polarity", PROPERTY_HINT_RANGE, "0,1,0.01"),
			"set_polarity_base_value", "get_polarity_base_value");
	ClassDB::bind_method(D_METHOD("set_polarity_parameter", "param"), &CombFilterDelay::set_polarity_parameter);
	ClassDB::bind_method(D_METHOD("get_polarity_parameter"), &CombFilterDelay::get_polarity_parameter);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "polarity_parameter", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
			"set_polarity_parameter", "get_polarity_parameter");
}

void CombFilterDelay::_validate_property(PropertyInfo &p_property) const {
	if (p_property.name == StringName("delay_time")) {
		p_property.hint_string = "0.001,0.05,0.0001,suffix:s";
	}
	if (p_property.name == StringName("polarity")) {
		p_property.type = Variant::INT;
		p_property.hint = PROPERTY_HINT_ENUM;
		p_property.hint_string = "Positive,Negative";
	}
}

CombFilterDelay::CombFilterDelay() {
	// Create default parameters
	Ref<ModulatedParameter> delay_time_param = memnew(ModulatedParameter);
	delay_time_param->set_base_value(0.01f); // 10ms delay (good for comb filtering)
	delay_time_param->set_mod_min(0.001f); // 1ms minimum
	delay_time_param->set_mod_max(0.05f); // 50ms maximum
	set_parameter(PARAM_DELAY_TIME, delay_time_param);

	Ref<ModulatedParameter> feedback_param = memnew(ModulatedParameter);
	feedback_param->set_base_value(0.7f); // 70% feedback
	feedback_param->set_mod_min(0.0f); // No feedback
	feedback_param->set_mod_max(0.95f); // 95% feedback (avoid instability)
	set_parameter(PARAM_FEEDBACK, feedback_param);

	Ref<ModulatedParameter> mix_param = memnew(ModulatedParameter);
	mix_param->set_base_value(0.5f); // 50% wet/dry mix
	mix_param->set_mod_min(0.0f); // Dry only
	mix_param->set_mod_max(1.0f); // Wet only
	set_parameter(PARAM_MIX, mix_param);

	Ref<ModulatedParameter> resonance_param = memnew(ModulatedParameter);
	resonance_param->set_base_value(0.5f); // 50% resonance
	resonance_param->set_mod_min(0.0f); // No resonance
	resonance_param->set_mod_max(0.99f); // High resonance (avoid instability)
	set_parameter(PARAM_RESONANCE, resonance_param);

	Ref<ModulatedParameter> polarity_param = memnew(ModulatedParameter);
	polarity_param->set_base_value(0.0f); // Positive comb filter
	polarity_param->set_mod_min(0.0f); // Positive comb filter
	polarity_param->set_mod_max(1.0f); // Negative comb filter
	set_parameter(PARAM_POLARITY, polarity_param);
}

CombFilterDelay::~CombFilterDelay() {
	// Cleanup if needed
}

float CombFilterDelay::process_sample(float sample, const Ref<SynthNoteContext> &context) {
	if (!context.is_valid())
		return sample; // Return original sample if context is invalid

	// Get parameter values
	float delay_time = 0.01f; // Default: 10ms
	float feedback = 0.7f; // Default: 70%
	float mix = 0.5f; // Default: 50% wet/dry
	float resonance = 0.5f; // Default: 50% resonance
	float polarity = 0.0f; // Default: Positive comb filter

	Ref<ModulatedParameter> delay_param = get_parameter(PARAM_DELAY_TIME);
	if (delay_param.is_valid()) {
		delay_time = delay_param->get_value(context);
	}

	Ref<ModulatedParameter> fb_param = get_parameter(PARAM_FEEDBACK);
	if (fb_param.is_valid()) {
		feedback = fb_param->get_value(context);
	}

	Ref<ModulatedParameter> mix_param = get_parameter(PARAM_MIX);
	if (mix_param.is_valid()) {
		mix = mix_param->get_value(context);
	}

	Ref<ModulatedParameter> resonance_param = get_parameter(PARAM_RESONANCE);
	if (resonance_param.is_valid()) {
		resonance = resonance_param->get_value(context);
	}

	Ref<ModulatedParameter> polarity_param = get_parameter(PARAM_POLARITY);
	if (polarity_param.is_valid()) {
		polarity = polarity_param->get_value(context);
	}

	// Determine polarity sign (positive or negative comb filter)
	float polarity_sign = (polarity >= 0.5f) ? -1.0f : 1.0f;

	// Apply resonance to feedback
	float effective_feedback = feedback * (0.5f + resonance * 0.5f);

	float input = sample;

	// Read delayed sample
	float delayed_sample = line.read_linear(comb_bias.apply(delay_time * sample_rate));

	// Calculate comb filtered output
	// For positive comb: input + delayed_sample
	// For negative comb: input - delayed_sample
	float comb_output = input + polarity_sign * delayed_sample;

	// Write to delay buffer with feedback
	line.push(input + delayed_sample * effective_feedback);

	// Mix dry and wet signals
	return input * (1.0f - mix) + comb_output * mix;
}

void CombFilterDelay::reset() {
	line.clear();
	comb_bias.reset();
}

int CombFilterDelay::get_line_samples() const {
	return DelayLine::samples_for(get_parameter_limit(PARAM_DELAY_TIME, 0.05f), sample_rate);
}

void CombFilterDelay::set_sample_rate(float p_sample_rate) {
	SynthAudioEffect::set_sample_rate(p_sample_rate);

	// Main thread only, before playback: reallocating here is allowed
	line.set_max_delay(get_line_samples());
	CombFilterDelay::reset();
}

Ref<SynthAudioEffect> CombFilterDelay::duplicate() const {
	Ref<CombFilterDelay> new_filter = memnew(CombFilterDelay);

	// Copy parameters
	Dictionary params = get_parameters();
	Array param_names = params.keys();
	for (int i = 0; i < param_names.size(); i++) {
		String name = param_names[i];
		Ref<ModulatedParameter> param = params[name];
		if (param.is_valid()) {
			Ref<ModulatedParameter> new_param = param->duplicate();
			new_filter->set_parameter(name, new_param);
		}
	}

	new_filter->set_sample_rate(sample_rate);

	return new_filter;
}

// Parameter accessors
void CombFilterDelay::set_resonance_parameter(const Ref<ModulatedParameter> &param) {
	if (param.is_valid()) {
		set_parameter(PARAM_RESONANCE, param);
	}
}

Ref<ModulatedParameter> CombFilterDelay::get_resonance_parameter() const {
	return get_parameter(PARAM_RESONANCE);
}

void CombFilterDelay::set_resonance_base_value(float p_value) {
	Ref<ModulatedParameter> param = get_resonance_parameter();
	if (param.is_valid()) {
		param->set_base_value(p_value);
	}
}

float CombFilterDelay::get_resonance_base_value() const {
	Ref<ModulatedParameter> param = get_resonance_parameter();
	if (param.is_valid()) {
		return param->get_base_value();
	}
	return 0.0f;
}

void CombFilterDelay::set_polarity_parameter(const Ref<ModulatedParameter> &param) {
	if (param.is_valid()) {
		set_parameter(PARAM_POLARITY, param);
	}
}

Ref<ModulatedParameter> CombFilterDelay::get_polarity_parameter() const {
	return get_parameter(PARAM_POLARITY);
}

void CombFilterDelay::set_polarity_base_value(float p_value) {
	Ref<ModulatedParameter> param = get_polarity_parameter();
	if (param.is_valid()) {
		param->set_base_value(p_value);
	}
}

float CombFilterDelay::get_polarity_base_value() const {
	Ref<ModulatedParameter> param = get_polarity_parameter();
	if (param.is_valid()) {
		return param->get_base_value();
	}
	return 0.0f;
}

} // namespace godot
