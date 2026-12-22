#include "reverse_delay.h"
#include <cmath>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {

// Define parameter name constants
const char *ReverseDelay::PARAM_DELAY_TIME = "delay_time";
const char *ReverseDelay::PARAM_FEEDBACK = "feedback";
const char *ReverseDelay::PARAM_MIX = "mix";
const char *ReverseDelay::PARAM_CROSSFADE = "crossfade";

void ReverseDelay::_bind_methods() {
	// Bind parameter accessors
	ClassDB::bind_method(D_METHOD("set_crossfade_base_value", "value"), &ReverseDelay::set_crossfade_base_value);
	ClassDB::bind_method(D_METHOD("get_crossfade_base_value"), &ReverseDelay::get_crossfade_base_value);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "crossfade_base_value", PROPERTY_HINT_RANGE, "0,0.5,0.01"),
			"set_crossfade_base_value", "get_crossfade_base_value");
	ClassDB::bind_method(D_METHOD("set_crossfade_parameter", "param"), &ReverseDelay::set_crossfade_parameter);
	ClassDB::bind_method(D_METHOD("get_crossfade_parameter"), &ReverseDelay::get_crossfade_parameter);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "crossfade_parameter", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
			"set_crossfade_parameter", "get_crossfade_parameter");
}

void ReverseDelay::_validate_property(PropertyInfo &p_property) const {
	if (p_property.name == StringName("delay_time")) {
		p_property.hint_string = "0.1,2,0.001,suffix:s";
	} else if (p_property.name == StringName("feedback")) {
		p_property.hint_string = "0,0.9,0.01";
	}
}

ReverseDelay::ReverseDelay() {
	// Create default parameters
	Ref<ModulatedParameter> delay_time_param = memnew(ModulatedParameter);
	delay_time_param->set_base_value(1.0f); // 1 second delay
	delay_time_param->set_mod_min(0.1f); // 100ms minimum
	delay_time_param->set_mod_max(2.0f); // 2 seconds maximum
	set_parameter(PARAM_DELAY_TIME, delay_time_param);

	Ref<ModulatedParameter> feedback_param = memnew(ModulatedParameter);
	feedback_param->set_base_value(0.3f); // 30% feedback
	feedback_param->set_mod_min(0.0f); // No feedback
	feedback_param->set_mod_max(0.9f); // 90% feedback (avoid instability)
	set_parameter(PARAM_FEEDBACK, feedback_param);

	Ref<ModulatedParameter> mix_param = memnew(ModulatedParameter);
	mix_param->set_base_value(0.5f); // 50% wet/dry mix
	mix_param->set_mod_min(0.0f); // Dry only
	mix_param->set_mod_max(1.0f); // Wet only
	set_parameter(PARAM_MIX, mix_param);

	Ref<ModulatedParameter> crossfade_param = memnew(ModulatedParameter);
	crossfade_param->set_base_value(0.1f); // 10% crossfade
	crossfade_param->set_mod_min(0.0f); // No crossfade
	crossfade_param->set_mod_max(0.5f); // 50% crossfade
	set_parameter(PARAM_CROSSFADE, crossfade_param);
}

ReverseDelay::~ReverseDelay() {
	// Cleanup if needed
}

float ReverseDelay::process_sample(float sample, const Ref<SynthNoteContext> &context) {
	if (!context.is_valid())
		return sample; // Return original sample if context is invalid

	// Get parameter values
	float delay_time = 1.0f; // Default: 1 second
	float feedback = 0.3f; // Default: 30%
	float mix = 0.5f; // Default: 50% wet/dry
	float crossfade = 0.1f; // Default: 10% crossfade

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

	Ref<ModulatedParameter> crossfade_param = get_parameter(PARAM_CROSSFADE);
	if (crossfade_param.is_valid()) {
		crossfade = crossfade_param->get_value(context);
	}

	float input = sample;

	// A new segment starts when the current one has played. Its length and fade
	// are latched, so changing delay_time never moves what is playing.
	if (position >= segment_length) {
		previous_length = segment_length; // 0 before the first segment
		const int max_segment = (line.get_max_delay() - 4) / 3;
		segment_length = CLAMP(static_cast<int>(delay_time * sample_rate), 2, max_segment);
		const float fade = MAX(MIN_FADE_SECONDS * sample_rate, crossfade * segment_length);
		fade_length = CLAMP(static_cast<int>(fade), 1, segment_length / 2);
		position = 0;
	}

	// The line holds what came in (plus feedback). Play the segment recorded just
	// before this one backwards: one sample further back into the past each
	// sample, so two samples further from the write position.
	float output = line.at(2 * position + 2);
	// The delayed signal that is fed back, in the order it arrived
	float fed_back = line.at(segment_length);

	// Crossfade from the segment before, which plays on past its end meanwhile.
	// The two weights sum to 1, so input near a segment's edge is heard in full.
	if (position < fade_length) {
		const float gain = (position + 0.5f) / fade_length;
		output *= gain;
		if (previous_length > 0) {
			output += line.at(2 * (previous_length + position) + 2) * (1.0f - gain);
			fed_back = fed_back * gain + line.at(previous_length) * (1.0f - gain);
		}
	}

	line.push(input + fed_back * feedback);
	position++;

	// Mix dry and wet signals
	return input * (1.0f - mix) + output * mix;
}

void ReverseDelay::reset() {
	line.clear();
	segment_length = 0;
	previous_length = 0;
	position = 0;
	fade_length = 1;
}

int ReverseDelay::get_line_samples() const {
	// Reading backwards reaches twice as far as the segment, and the one before
	// it plays on for up to half a segment: three segments, and two samples of
	// offset.
	const float seconds = get_parameter_limit(PARAM_DELAY_TIME, 2.0f);
	const int segment = DelayLine::samples_for(seconds, sample_rate);
	return 3 * MAX(segment, 2) + 4;
}

void ReverseDelay::parameters_changed() {
	const int samples = get_line_samples();
	if (samples != line.get_max_delay()) {
		line.set_max_delay(samples);
		reset();
	}
}

void ReverseDelay::set_sample_rate(float p_sample_rate) {
	SynthAudioEffect::set_sample_rate(p_sample_rate);

	// Main thread only, before playback: reallocating here is allowed
	line.set_max_delay(get_line_samples());
	reset();
}

float ReverseDelay::get_tail_length() const {
	float delay_time = 1.0f;
	float feedback = 0.3f;
	float crossfade = 0.1f;

	Ref<ModulatedParameter> delay_param = get_parameter(PARAM_DELAY_TIME);
	if (delay_param.is_valid()) {
		delay_time = delay_param->get_base_value();
	}
	Ref<ModulatedParameter> fb_param = get_parameter(PARAM_FEEDBACK);
	if (fb_param.is_valid()) {
		feedback = fb_param->get_base_value();
	}
	Ref<ModulatedParameter> crossfade_param = get_parameter(PARAM_CROSSFADE);
	if (crossfade_param.is_valid()) {
		crossfade = crossfade_param->get_base_value();
	}

	// The last input of a segment, played past the next one's end, comes out up
	// to two segments and two fades later. Each repeat is one segment after that.
	const float fade = MIN(MAX(MIN_FADE_SECONDS, crossfade * delay_time), 0.5f * delay_time);
	const float first = 2.0f * (delay_time + fade);
	if (feedback < 0.001f) {
		return first;
	}
	return first + delay_time * std::log(0.001f) / std::log(MIN(feedback, 0.999f));
}

Ref<SynthAudioEffect> ReverseDelay::duplicate() const {
	Ref<ReverseDelay> new_delay = memnew(ReverseDelay);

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
void ReverseDelay::set_crossfade_parameter(const Ref<ModulatedParameter> &param) {
	if (param.is_valid()) {
		set_parameter(PARAM_CROSSFADE, param);
	}
}

Ref<ModulatedParameter> ReverseDelay::get_crossfade_parameter() const {
	return get_parameter(PARAM_CROSSFADE);
}

void ReverseDelay::set_crossfade_base_value(float p_value) {
	Ref<ModulatedParameter> param = get_crossfade_parameter();
	if (param.is_valid()) {
		param->set_base_value(p_value);
	}
}

float ReverseDelay::get_crossfade_base_value() const {
	Ref<ModulatedParameter> param = get_crossfade_parameter();
	if (param.is_valid()) {
		return param->get_base_value();
	}
	return 0.0f;
}

float ReverseDelay::get_echo_gap() const {
	// Two segments, each with its crossfade into the next
	const float delay_time = get_parameter_reach(PARAM_DELAY_TIME, 1.0f);
	const float crossfade = get_parameter_reach(PARAM_CROSSFADE, 0.1f);
	const float fade = MIN(MAX(0.002f, crossfade * delay_time), 0.5f * delay_time);
	return 2.0f * (delay_time + fade);
}

} // namespace godot
