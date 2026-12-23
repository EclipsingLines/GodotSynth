#include "multi_tap_delay.h"
#include <cmath>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {

// Define parameter name constants
const char *MultiTapDelay::PARAM_BASE_DELAY = "base_delay";
const char *MultiTapDelay::PARAM_FEEDBACK = "feedback";
const char *MultiTapDelay::PARAM_MIX = "mix";
const char *MultiTapDelay::PARAM_SPREAD = "spread";
const char *MultiTapDelay::PARAM_TAPS = "taps";
const char *MultiTapDelay::PARAM_DECAY = "decay";

void MultiTapDelay::_bind_methods() {
	// Bind parameter accessors

	ClassDB::bind_method(D_METHOD("set_base_delay_base_value", "value"), &MultiTapDelay::set_base_delay_base_value);
	ClassDB::bind_method(D_METHOD("get_base_delay_base_value"), &MultiTapDelay::get_base_delay_base_value);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "base_delay", PROPERTY_HINT_RANGE, "0.05,1,0.001,suffix:s"),
			"set_base_delay_base_value", "get_base_delay_base_value");
	ClassDB::bind_method(D_METHOD("set_base_delay_parameter", "param"), &MultiTapDelay::set_base_delay_parameter);
	ClassDB::bind_method(D_METHOD("get_base_delay_parameter"), &MultiTapDelay::get_base_delay_parameter);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "base_delay_parameter", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
			"set_base_delay_parameter", "get_base_delay_parameter");

	ClassDB::bind_method(D_METHOD("set_feedback_base_value", "value"), &MultiTapDelay::set_feedback_base_value);
	ClassDB::bind_method(D_METHOD("get_feedback_base_value"), &MultiTapDelay::get_feedback_base_value);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "feedback", PROPERTY_HINT_RANGE, "0,0.9,0.01"),
			"set_feedback_base_value", "get_feedback_base_value");
	ClassDB::bind_method(D_METHOD("set_feedback_parameter", "param"), &MultiTapDelay::set_feedback_parameter);
	ClassDB::bind_method(D_METHOD("get_feedback_parameter"), &MultiTapDelay::get_feedback_parameter);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "feedback_parameter", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
			"set_feedback_parameter", "get_feedback_parameter");

	ClassDB::bind_method(D_METHOD("set_mix_base_value", "value"), &MultiTapDelay::set_mix_base_value);
	ClassDB::bind_method(D_METHOD("get_mix_base_value"), &MultiTapDelay::get_mix_base_value);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "mix", PROPERTY_HINT_RANGE, "0,1,0.01"),
			"set_mix_base_value", "get_mix_base_value");
	ClassDB::bind_method(D_METHOD("set_mix_parameter", "param"), &MultiTapDelay::set_mix_parameter);
	ClassDB::bind_method(D_METHOD("get_mix_parameter"), &MultiTapDelay::get_mix_parameter);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "mix_parameter", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
			"set_mix_parameter", "get_mix_parameter");

	ClassDB::bind_method(D_METHOD("set_spread_base_value", "value"), &MultiTapDelay::set_spread_base_value);
	ClassDB::bind_method(D_METHOD("get_spread_base_value"), &MultiTapDelay::get_spread_base_value);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "spread", PROPERTY_HINT_RANGE, "0.1,2,0.01"),
			"set_spread_base_value", "get_spread_base_value");
	ClassDB::bind_method(D_METHOD("set_spread_parameter", "param"), &MultiTapDelay::set_spread_parameter);
	ClassDB::bind_method(D_METHOD("get_spread_parameter"), &MultiTapDelay::get_spread_parameter);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "spread_parameter", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
			"set_spread_parameter", "get_spread_parameter");

	ClassDB::bind_method(D_METHOD("set_taps_base_value", "value"), &MultiTapDelay::set_taps_base_value);
	ClassDB::bind_method(D_METHOD("get_taps_base_value"), &MultiTapDelay::get_taps_base_value);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "taps", PROPERTY_HINT_RANGE, "2,8,1"),
			"set_taps_base_value", "get_taps_base_value");
	ClassDB::bind_method(D_METHOD("set_taps_parameter", "param"), &MultiTapDelay::set_taps_parameter);
	ClassDB::bind_method(D_METHOD("get_taps_parameter"), &MultiTapDelay::get_taps_parameter);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "taps_parameter", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
			"set_taps_parameter", "get_taps_parameter");

	ClassDB::bind_method(D_METHOD("set_decay_base_value", "value"), &MultiTapDelay::set_decay_base_value);
	ClassDB::bind_method(D_METHOD("get_decay_base_value"), &MultiTapDelay::get_decay_base_value);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "decay", PROPERTY_HINT_RANGE, "0.1,0.95,0.01"),
			"set_decay_base_value", "get_decay_base_value");
	ClassDB::bind_method(D_METHOD("set_decay_parameter", "param"), &MultiTapDelay::set_decay_parameter);
	ClassDB::bind_method(D_METHOD("get_decay_parameter"), &MultiTapDelay::get_decay_parameter);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "decay_parameter", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
			"set_decay_parameter", "get_decay_parameter");
}

// The taps are summed and fed back, so the loop gain is feedback times the sum
// of the tap levels, which can be far above 1. Up to LOOP_KNEE it is exactly
// that, as it always was. Above it, the rest of the feedback range is spread
// from LOOP_KNEE to LOOP_MAX. Returns the gain for the summed taps.
static float tap_feedback(float p_feedback, float p_level_sum) {
	static constexpr float LOOP_KNEE = 0.8f;
	static constexpr float LOOP_MAX = 0.95f;
	const float amount = MIN(std::fabs(p_feedback), 1.0f);
	if (amount * p_level_sum <= LOOP_KNEE) {
		return p_feedback;
	}
	const float knee = LOOP_KNEE / p_level_sum;
	const float loop = LOOP_KNEE + (LOOP_MAX - LOOP_KNEE) * (amount - knee) / (1.0f - knee);
	return std::copysign(loop / p_level_sum, p_feedback);
}

MultiTapDelay::MultiTapDelay() {
	// Create default parameters
	Ref<ModulatedParameter> base_delay_param = memnew(ModulatedParameter);
	base_delay_param->set_base_value(0.3f); // 300ms base delay
	base_delay_param->set_mod_min(0.05f); // 50ms minimum
	base_delay_param->set_mod_max(1.0f); // 1 second maximum
	set_parameter(PARAM_BASE_DELAY, base_delay_param);

	Ref<ModulatedParameter> feedback_param = memnew(ModulatedParameter);
	feedback_param->set_base_value(0.3f); // 30% feedback
	feedback_param->set_mod_min(0.0f); // No feedback
	feedback_param->set_mod_max(0.9f); // 90% feedback
	set_parameter(PARAM_FEEDBACK, feedback_param);

	Ref<ModulatedParameter> mix_param = memnew(ModulatedParameter);
	mix_param->set_base_value(0.5f); // 50% wet/dry mix
	mix_param->set_mod_min(0.0f); // Dry only
	mix_param->set_mod_max(1.0f); // Wet only
	set_parameter(PARAM_MIX, mix_param);

	Ref<ModulatedParameter> spread_param = memnew(ModulatedParameter);
	spread_param->set_base_value(0.5f); // 50% spread
	spread_param->set_mod_min(0.1f); // Minimal spread
	spread_param->set_mod_max(2.0f); // Maximum spread
	set_parameter(PARAM_SPREAD, spread_param);

	Ref<ModulatedParameter> taps_param = memnew(ModulatedParameter);
	taps_param->set_base_value(4.0f); // 4 taps
	taps_param->set_mod_min(2.0f); // Minimum 2 taps
	taps_param->set_mod_max(8.0f); // Maximum 8 taps
	set_parameter(PARAM_TAPS, taps_param);

	Ref<ModulatedParameter> decay_param = memnew(ModulatedParameter);
	decay_param->set_base_value(0.7f); // 70% decay
	decay_param->set_mod_min(0.1f); // Minimal decay
	decay_param->set_mod_max(0.95f); // Maximum decay
	set_parameter(PARAM_DECAY, decay_param);

	// Initialize taps
	update_taps(0.3f, 0.5f, 4, 0.7f);
}

MultiTapDelay::~MultiTapDelay() {
	// Clean up resources
}

void MultiTapDelay::update_taps(float base_delay, float spread, int num_taps, float decay) {
	// Called on every sample: the taps are only rebuilt (a pow() each) when one
	// of the four values they are made from changes.
	if (num_taps == static_cast<int>(taps.size()) && base_delay == taps_base_delay && spread == taps_spread && decay == taps_decay) {
		return;
	}
	taps_base_delay = base_delay;
	taps_spread = spread;
	taps_decay = decay;
	taps.clear();

	for (int i = 0; i < num_taps; i++) {
		DelayTap tap;

		// Calculate delay time for this tap
		// Each tap is progressively further apart based on spread
		float tap_multiplier = 1.0f + (i * spread);
		tap.delay_time = base_delay * tap_multiplier;

		// Calculate level for this tap (decaying)
		tap.level = std::pow(decay, i);

		taps.push_back(tap);
	}
}

float MultiTapDelay::process_sample(float sample, const Ref<SynthNoteContext> &context) {
	if (!context.is_valid())
		return sample; // Return original sample if context is invalid

	// Get parameter values
	float base_delay = 0.3f; // Default: 300ms
	float feedback = 0.3f; // Default: 30%
	float mix = 0.5f; // Default: 50% wet/dry
	float spread = 0.5f; // Default: 50% spread
	int num_taps = 4; // Default: 4 taps
	float decay = 0.7f; // Default: 70% decay

	ModulatedParameter *base_delay_param = find_parameter(PARAM_BASE_DELAY);
	if (base_delay_param) {
		base_delay = base_delay_param->get_value(context);
	}

	ModulatedParameter *fb_param = find_parameter(PARAM_FEEDBACK);
	if (fb_param) {
		feedback = fb_param->get_value(context);
	}

	ModulatedParameter *mix_param = find_parameter(PARAM_MIX);
	if (mix_param) {
		mix = mix_param->get_value(context);
	}

	ModulatedParameter *spread_param = find_parameter(PARAM_SPREAD);
	if (spread_param) {
		spread = spread_param->get_value(context);
	}

	ModulatedParameter *taps_param = find_parameter(PARAM_TAPS);
	if (taps_param) {
		num_taps = static_cast<int>(taps_param->get_value(context));
		// Ensure we have at least 2 taps, and no more than there is room for
		num_taps = CLAMP(num_taps, 2, static_cast<int>(tap_bias.size()));
	}

	ModulatedParameter *decay_param = find_parameter(PARAM_DECAY);
	if (decay_param) {
		decay = decay_param->get_value(context);
	}

	// Update taps if parameters have changed
	update_taps(base_delay, spread, num_taps, decay);

	float input = sample;
	float output = 0.0f;
	float level_sum = 0.0f;

	// Process each tap
	for (size_t t = 0; t < taps.size(); t++) {
		const float delay_samples = taps[t].delay_time * sample_rate;
		const float read_delay = t < tap_bias.size() ? tap_bias[t].apply(delay_samples) : delay_samples;

		// Read delayed sample and add to output
		output += line.read_linear(read_delay) * taps[t].level;
		level_sum += taps[t].level;
	}

	// Write to delay buffer with feedback
	line.push(input + output * tap_feedback(feedback, level_sum));

	// Mix dry and wet signals
	return input * (1.0f - mix) + output * mix;
}

void MultiTapDelay::reset() {
	line.clear();
	for (DelayReadBias &bias : tap_bias) {
		bias.reset();
	}
}

void MultiTapDelay::size_line() {
	const float delay_limit = get_parameter_limit(PARAM_BASE_DELAY, 1.0f);
	const float spread_limit = MAX(0.0f, get_parameter_limit(PARAM_SPREAD, 2.0f));
	const int taps_limit = static_cast<int>(CLAMP(get_parameter_limit(PARAM_TAPS, 8.0f), 2.0f, 64.0f));
	// The last tap is the longest one (see update_taps). The default ranges
	// allow 15 s, a 4 MB buffer in every pooled voice, so the line stops at
	// MAX_LINE_SECONDS and longer taps are read there.
	const float longest = MIN(MAX_LINE_SECONDS, delay_limit * (1.0f + (taps_limit - 1) * spread_limit));
	line.set_max_delay(DelayLine::samples_for(longest, sample_rate));
	tap_bias.resize(taps_limit);
	taps.reserve(taps_limit); // update_taps() runs on the audio thread
}

void MultiTapDelay::parameters_changed() {
	size_line();
}

void MultiTapDelay::set_sample_rate(float p_sample_rate) {
	SynthAudioEffect::set_sample_rate(p_sample_rate);

	// Main thread only, before playback: reallocating here is allowed
	size_line();
	reset();
}

float MultiTapDelay::get_tail_length() const {
	// Get the base delay and feedback parameters
	float base_delay = 0.3f; // Default: 300ms
	float feedback = 0.3f; // Default: 30%
	float spread = 0.5f; // Default: 50% spread
	int num_taps = 4; // Default: 4 taps
	float decay = 0.7f; // Default: 70% decay

	ModulatedParameter *base_delay_param = find_parameter(PARAM_BASE_DELAY);
	if (base_delay_param) {
		base_delay = get_parameter_reach(PARAM_BASE_DELAY, base_delay);
	}

	ModulatedParameter *fb_param = find_parameter(PARAM_FEEDBACK);
	if (fb_param) {
		feedback = get_parameter_reach(PARAM_FEEDBACK, feedback);
	}

	ModulatedParameter *spread_param = find_parameter(PARAM_SPREAD);
	if (spread_param) {
		spread = get_parameter_reach(PARAM_SPREAD, spread);
	}

	ModulatedParameter *taps_param = find_parameter(PARAM_TAPS);
	if (taps_param) {
		num_taps = static_cast<int>(get_parameter_reach(PARAM_TAPS, num_taps));
		num_taps = std::max(2, num_taps);
	}

	ModulatedParameter *decay_param = find_parameter(PARAM_DECAY);
	if (decay_param) {
		decay = decay_param->get_base_value();
	}
	num_taps = MIN(num_taps, static_cast<int>(tap_bias.size()));

	// The line can be shorter than the longest tap, which then reads at its end
	const float line_seconds = line.get_max_delay() / sample_rate;
	const float longest_tap = MIN(base_delay * (1.0f + (num_taps - 1) * spread), line_seconds);

	float level_sum = 0.0f;
	for (int i = 0; i < num_taps; i++) {
		level_sum += std::pow(decay, i);
	}
	const double gain = std::fabs(tap_feedback(feedback, level_sum));
	if (gain < 0.001 || base_delay <= 0.0f) {
		return longest_tap; // Just one pass
	}

	// The echoes die away as exp(-rate * t), where the taps, each weighted by
	// exp(rate * its delay), make up a loop gain of exactly 1. Bisect for it.
	double low = 0.0;
	double high = std::log(1.0 / gain) / MIN(base_delay, line_seconds);
	for (int step = 0; step < 50; step++) {
		const double rate = 0.5 * (low + high);
		double loop = 0.0;
		for (int i = 0; i < num_taps; i++) {
			const double time = MIN(base_delay * (1.0f + i * spread), line_seconds);
			loop += gain * std::pow(decay, i) * std::exp(rate * time);
		}
		if (loop < 1.0) {
			low = rate;
		} else {
			high = rate;
		}
	}

	// The first pass, which the taps together can make level_sum times as loud
	// as the input, then the decay to -60 dB
	return longest_tap + static_cast<float>(std::log(1000.0 * MAX(level_sum, 1.0f)) / MAX(low, 1.0e-3));
}

float MultiTapDelay::get_echo_gap() const {
	// From the input to the first tap, or from one tap to the next (see
	// update_taps), however many taps there are.
	return get_parameter_reach(PARAM_BASE_DELAY, 0.3f) * MAX(1.0f, get_parameter_reach(PARAM_SPREAD, 0.5f));
}

bool MultiTapDelay::can_mute_output() const {
	// The taps' levels and number too: a later tap that is turned down
	// for a while leaves a longer silence between the ones that are heard.
	return is_modulated(PARAM_MIX) || is_modulated(PARAM_DECAY) || is_modulated(PARAM_TAPS);
}

Ref<SynthAudioEffect> MultiTapDelay::duplicate() const {
	Ref<MultiTapDelay> new_delay = memnew(MultiTapDelay);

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

	// Update taps based on current parameters
	float base_delay = 0.3f;
	float spread = 0.5f;
	int num_taps = 4;
	float decay = 0.7f;

	Ref<ModulatedParameter> base_delay_param = get_parameter(PARAM_BASE_DELAY);
	if (base_delay_param.is_valid()) {
		base_delay = base_delay_param->get_base_value();
	}

	Ref<ModulatedParameter> spread_param = get_parameter(PARAM_SPREAD);
	if (spread_param.is_valid()) {
		spread = spread_param->get_base_value();
	}

	Ref<ModulatedParameter> taps_param = get_parameter(PARAM_TAPS);
	if (taps_param.is_valid()) {
		num_taps = static_cast<int>(taps_param->get_base_value());
	}

	Ref<ModulatedParameter> decay_param = get_parameter(PARAM_DECAY);
	if (decay_param.is_valid()) {
		decay = decay_param->get_base_value();
	}

	new_delay->update_taps(base_delay, spread, num_taps, decay);

	return new_delay;
}

// Parameter accessors
void MultiTapDelay::set_base_delay_parameter(const Ref<ModulatedParameter> &param) {
	if (param.is_valid()) {
		set_parameter(PARAM_BASE_DELAY, param);
	}
}

Ref<ModulatedParameter> MultiTapDelay::get_base_delay_parameter() const {
	return get_parameter(PARAM_BASE_DELAY);
}

void MultiTapDelay::set_base_delay_base_value(float p_value) {
	Ref<ModulatedParameter> param = get_base_delay_parameter();
	if (param.is_valid()) {
		param->set_base_value(p_value);
	}
}

float MultiTapDelay::get_base_delay_base_value() const {
	Ref<ModulatedParameter> param = get_base_delay_parameter();
	if (param.is_valid()) {
		return param->get_base_value();
	}
	return 0.0f;
}

void MultiTapDelay::set_feedback_parameter(const Ref<ModulatedParameter> &param) {
	if (param.is_valid()) {
		set_parameter(PARAM_FEEDBACK, param);
	}
}

Ref<ModulatedParameter> MultiTapDelay::get_feedback_parameter() const {
	return get_parameter(PARAM_FEEDBACK);
}

void MultiTapDelay::set_feedback_base_value(float p_value) {
	Ref<ModulatedParameter> param = get_feedback_parameter();
	if (param.is_valid()) {
		param->set_base_value(p_value);
	}
}

float MultiTapDelay::get_feedback_base_value() const {
	Ref<ModulatedParameter> param = get_feedback_parameter();
	if (param.is_valid()) {
		return param->get_base_value();
	}
	return 0.0f;
}

void MultiTapDelay::set_mix_parameter(const Ref<ModulatedParameter> &param) {
	if (param.is_valid()) {
		set_parameter(PARAM_MIX, param);
	}
}

Ref<ModulatedParameter> MultiTapDelay::get_mix_parameter() const {
	return get_parameter(PARAM_MIX);
}

void MultiTapDelay::set_mix_base_value(float p_value) {
	Ref<ModulatedParameter> param = get_mix_parameter();
	if (param.is_valid()) {
		param->set_base_value(p_value);
	}
}

float MultiTapDelay::get_mix_base_value() const {
	Ref<ModulatedParameter> param = get_mix_parameter();
	if (param.is_valid()) {
		return param->get_base_value();
	}
	return 0.0f;
}

void MultiTapDelay::set_spread_parameter(const Ref<ModulatedParameter> &param) {
	if (param.is_valid()) {
		set_parameter(PARAM_SPREAD, param);
	}
}

Ref<ModulatedParameter> MultiTapDelay::get_spread_parameter() const {
	return get_parameter(PARAM_SPREAD);
}

void MultiTapDelay::set_spread_base_value(float p_value) {
	Ref<ModulatedParameter> param = get_spread_parameter();
	if (param.is_valid()) {
		param->set_base_value(p_value);
	}
}

float MultiTapDelay::get_spread_base_value() const {
	Ref<ModulatedParameter> param = get_spread_parameter();
	if (param.is_valid()) {
		return param->get_base_value();
	}
	return 0.0f;
}

void MultiTapDelay::set_taps_parameter(const Ref<ModulatedParameter> &param) {
	if (param.is_valid()) {
		set_parameter(PARAM_TAPS, param);
	}
}

Ref<ModulatedParameter> MultiTapDelay::get_taps_parameter() const {
	return get_parameter(PARAM_TAPS);
}

void MultiTapDelay::set_taps_base_value(float p_value) {
	Ref<ModulatedParameter> param = get_taps_parameter();
	if (param.is_valid()) {
		param->set_base_value(p_value);
	}
}

float MultiTapDelay::get_taps_base_value() const {
	Ref<ModulatedParameter> param = get_taps_parameter();
	if (param.is_valid()) {
		return param->get_base_value();
	}
	return 0.0f;
}

void MultiTapDelay::set_decay_parameter(const Ref<ModulatedParameter> &param) {
	if (param.is_valid()) {
		set_parameter(PARAM_DECAY, param);
	}
}

Ref<ModulatedParameter> MultiTapDelay::get_decay_parameter() const {
	return get_parameter(PARAM_DECAY);
}

void MultiTapDelay::set_decay_base_value(float p_value) {
	Ref<ModulatedParameter> param = get_decay_parameter();
	if (param.is_valid()) {
		param->set_base_value(p_value);
	}
}

float MultiTapDelay::get_decay_base_value() const {
	Ref<ModulatedParameter> param = get_decay_parameter();
	if (param.is_valid()) {
		return param->get_base_value();
	}
	return 0.0f;
}

} // namespace godot
