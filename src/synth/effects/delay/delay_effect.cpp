#include "delay_effect.h"
#include <cmath>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {

// Define parameter name constants
const char *DelayEffect::PARAM_DELAY_TIME = "delay_time";
const char *DelayEffect::PARAM_FEEDBACK = "feedback";
const char *DelayEffect::PARAM_MIX = "mix";

void DelayEffect::_bind_methods() {
	// Bind parameter accessors - base values first, then modulated parameters
	// Delay Time
	ClassDB::bind_method(D_METHOD("set_delay_time_base_value", "value"), &DelayEffect::set_delay_time_base_value);
	ClassDB::bind_method(D_METHOD("get_delay_time_base_value"), &DelayEffect::get_delay_time_base_value);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "delay_time", PROPERTY_HINT_RANGE, "0.01,2,0.001,suffix:s"),
			"set_delay_time_base_value", "get_delay_time_base_value");

	ClassDB::bind_method(D_METHOD("set_delay_time_parameter", "param"), &DelayEffect::set_delay_time_parameter);
	ClassDB::bind_method(D_METHOD("get_delay_time_parameter"), &DelayEffect::get_delay_time_parameter);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "delay_time_parameter", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
			"set_delay_time_parameter", "get_delay_time_parameter");

	// Feedback
	ClassDB::bind_method(D_METHOD("set_feedback_base_value", "value"), &DelayEffect::set_feedback_base_value);
	ClassDB::bind_method(D_METHOD("get_feedback_base_value"), &DelayEffect::get_feedback_base_value);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "feedback", PROPERTY_HINT_RANGE, "0,0.95,0.01"),
			"set_feedback_base_value", "get_feedback_base_value");

	ClassDB::bind_method(D_METHOD("set_feedback_parameter", "param"), &DelayEffect::set_feedback_parameter);
	ClassDB::bind_method(D_METHOD("get_feedback_parameter"), &DelayEffect::get_feedback_parameter);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "feedback_parameter", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
			"set_feedback_parameter", "get_feedback_parameter");

	// Mix
	ClassDB::bind_method(D_METHOD("set_mix_base_value", "value"), &DelayEffect::set_mix_base_value);
	ClassDB::bind_method(D_METHOD("get_mix_base_value"), &DelayEffect::get_mix_base_value);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "mix", PROPERTY_HINT_RANGE, "0,1,0.01"),
			"set_mix_base_value", "get_mix_base_value");

	ClassDB::bind_method(D_METHOD("set_mix_parameter", "param"), &DelayEffect::set_mix_parameter);
	ClassDB::bind_method(D_METHOD("get_mix_parameter"), &DelayEffect::get_mix_parameter);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "mix_parameter", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
			"set_mix_parameter", "get_mix_parameter");
}

DelayEffect::DelayEffect() {
	// Create default parameters
	Ref<ModulatedParameter> delay_time_param = memnew(ModulatedParameter);
	delay_time_param->set_base_value(0.5f); // 500ms delay
	delay_time_param->set_mod_min(0.01f); // 10ms minimum
	delay_time_param->set_mod_max(2.0f); // 2 seconds maximum
	set_parameter(PARAM_DELAY_TIME, delay_time_param);

	Ref<ModulatedParameter> feedback_param = memnew(ModulatedParameter);
	feedback_param->set_base_value(0.3f); // 30% feedback
	feedback_param->set_mod_min(0.0f); // No feedback
	feedback_param->set_mod_max(0.95f); // Almost 100% feedback (avoid instability)
	set_parameter(PARAM_FEEDBACK, feedback_param);

	Ref<ModulatedParameter> mix_param = memnew(ModulatedParameter);
	mix_param->set_base_value(0.5f); // 50% wet/dry mix
	mix_param->set_mod_min(0.0f); // Dry only
	mix_param->set_mod_max(1.0f); // Wet only
	set_parameter(PARAM_MIX, mix_param);
}

DelayEffect::~DelayEffect() {
	// Clean up resources
}

float DelayEffect::process_sample(float sample, const Ref<SynthNoteContext> &context) {
	if (!context.is_valid())
		return sample; // Return original sample if context is invalid

	// Get parameter values
	float delay_time = 0.5f; // Default: 500ms
	float feedback = 0.3f; // Default: 30%
	float mix = 0.5f; // Default: 50% wet/dry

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

	// Read before writing, so the delay is counted from this sample
	float delayed_sample = line.read_linear(read_bias.apply(delay_time * sample_rate));

	// Write to delay buffer with feedback
	line.push(sample + delayed_sample * feedback);

	// Mix dry and wet signals
	return sample * (1.0f - mix) + delayed_sample * mix;
}

void DelayEffect::reset() {
	line.clear();
	read_bias.reset();
}

int DelayEffect::get_line_samples() const {
	return DelayLine::samples_for(get_parameter_limit(PARAM_DELAY_TIME, 2.0f), sample_rate);
}

void DelayEffect::parameters_changed() {
	line.set_max_delay(get_line_samples());
}

void DelayEffect::set_sample_rate(float p_sample_rate) {
	SynthAudioEffect::set_sample_rate(p_sample_rate);

	// Main thread only, before playback: reallocating here is allowed
	line.set_max_delay(get_line_samples());
	DelayEffect::reset();
}

float DelayEffect::get_tail_length() const {
	// Get the delay time parameter
	float delay_time = 0.5f; // Default: 500ms
	float feedback = 0.3f; // Default: 30%

	Ref<ModulatedParameter> delay_param = get_parameter(PARAM_DELAY_TIME);
	if (delay_param.is_valid()) {
		delay_time = get_parameter_reach(PARAM_DELAY_TIME, delay_time);
	}

	Ref<ModulatedParameter> fb_param = get_parameter(PARAM_FEEDBACK);
	if (fb_param.is_valid()) {
		feedback = get_parameter_reach(PARAM_FEEDBACK, feedback);
	}

	// Calculate tail length based on delay time and feedback
	// For a delay effect, the tail length depends on how many times the signal
	// will repeat at an audible level. We use a threshold of -60dB (0.001 amplitude)

	if (feedback < 0.001f) {
		return delay_time; // Just one repeat
	}

	// Calculate number of repeats to reach -60dB
	// Formula: feedback^n < 0.001, solve for n: n = log(0.001)/log(feedback)
	float repeats = std::log(0.001f) / std::log(feedback);
	if (repeats < 0) {
		// If feedback > 1 (which shouldn't happen but just in case),
		// this would give a negative value, so cap it
		repeats = 10.0f;
	}

	// Return total tail length: delay_time * sum of geometric series
	// This is approximately delay_time * repeats for feedback < 1
	return delay_time * repeats;
}

float DelayEffect::get_echo_gap() const {
	return get_parameter_reach(PARAM_DELAY_TIME, 0.5f);
}

bool DelayEffect::can_mute_output() const {
	return is_modulated(PARAM_MIX);
}

Ref<SynthAudioEffect> DelayEffect::duplicate() const {
	Ref<DelayEffect> new_delay = memnew(DelayEffect);

	// Copy parameters
	Dictionary params = get_parameters();
	Array param_names = params.keys();
	for (int i = 0; i < param_names.size(); i++) {
		String name = param_names[i];
		Ref<ModulatedParameter> param = params[name];
		if (param.is_valid()) {
			Ref<ModulatedParameter> new_param = param->duplicate();
			new_delay->set_parameter(name, new_param);
		}
	}

	new_delay->set_sample_rate(sample_rate);

	return new_delay;
}

// Parameter accessors
void DelayEffect::set_delay_time_parameter(const Ref<ModulatedParameter> &param) {
	if (param.is_valid()) {
		set_parameter(PARAM_DELAY_TIME, param);
	}
}

Ref<ModulatedParameter> DelayEffect::get_delay_time_parameter() const {
	return get_parameter(PARAM_DELAY_TIME);
}

void DelayEffect::set_delay_time_base_value(float p_value) {
	Ref<ModulatedParameter> param = get_delay_time_parameter();
	if (param.is_valid()) {
		param->set_base_value(p_value);
	}
}

float DelayEffect::get_delay_time_base_value() const {
	Ref<ModulatedParameter> param = get_delay_time_parameter();
	if (param.is_valid()) {
		return param->get_base_value();
	}
	return 0.0f;
}

void DelayEffect::set_feedback_parameter(const Ref<ModulatedParameter> &param) {
	if (param.is_valid()) {
		set_parameter(PARAM_FEEDBACK, param);
	}
}

Ref<ModulatedParameter> DelayEffect::get_feedback_parameter() const {
	return get_parameter(PARAM_FEEDBACK);
}

void DelayEffect::set_feedback_base_value(float p_value) {
	Ref<ModulatedParameter> param = get_feedback_parameter();
	if (param.is_valid()) {
		param->set_base_value(p_value);
	}
}

float DelayEffect::get_feedback_base_value() const {
	Ref<ModulatedParameter> param = get_feedback_parameter();
	if (param.is_valid()) {
		return param->get_base_value();
	}
	return 0.0f;
}

void DelayEffect::set_mix_parameter(const Ref<ModulatedParameter> &param) {
	if (param.is_valid()) {
		set_parameter(PARAM_MIX, param);
	}
}

Ref<ModulatedParameter> DelayEffect::get_mix_parameter() const {
	return get_parameter(PARAM_MIX);
}

void DelayEffect::set_mix_base_value(float p_value) {
	Ref<ModulatedParameter> param = get_mix_parameter();
	if (param.is_valid()) {
		param->set_base_value(p_value);
	}
}

float DelayEffect::get_mix_base_value() const {
	Ref<ModulatedParameter> param = get_mix_parameter();
	if (param.is_valid()) {
		return param->get_base_value();
	}
	return 0.0f;
}

} // namespace godot
