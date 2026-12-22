#include "flanger.h"
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>

namespace godot {

const char *const Flanger::PARAMETER_NAMES[] = { "rate", "depth", "delay", "feedback", "mix", "stereo_phase" };

void Flanger::_bind_methods() {
	ADD_MODULATION_PARAMETER("rate", RATE);
	ADD_MODULATION_PARAMETER("depth", DEPTH);
	ADD_MODULATION_PARAMETER("delay", DELAY);
	ADD_MODULATION_PARAMETER("feedback", FEEDBACK);
	ADD_MODULATION_PARAMETER("mix", MIX);
	ADD_MODULATION_PARAMETER("stereo_phase", STEREO_PHASE);
}

Flanger::Flanger() {
	add_range_parameter(PARAMETER_NAMES[RATE], 0.25f, 0.01f, 10.0f);
	add_range_parameter(PARAMETER_NAMES[DEPTH], 0.7f, 0.0f, 1.0f);
	add_range_parameter(PARAMETER_NAMES[DELAY], 0.001f, MIN_DELAY_SECONDS, MAX_DELAY_SECONDS);
	add_range_parameter(PARAMETER_NAMES[FEEDBACK], 0.5f, -MAX_FEEDBACK, MAX_FEEDBACK);
	add_range_parameter(PARAMETER_NAMES[MIX], 0.5f, 0.0f, 1.0f);
	add_range_parameter(PARAMETER_NAMES[STEREO_PHASE], 0.25f, 0.0f, 1.0f);
	for (DelayLine &line : lines) {
		line.set_max_delay(DelayLine::samples_for(MAX_DELAY_SECONDS, sample_rate));
	}
}

const char *const *Flanger::get_parameter_names(int &r_count) const {
	r_count = PARAMETER_COUNT;
	return PARAMETER_NAMES;
}

void Flanger::process_frame(float *p_samples, int p_count, const Ref<SynthNoteContext> &p_context) {
	const float rate = param_value(PARAMETER_NAMES[RATE], p_context, 0.25f);
	const float depth = depth_smooth.next(CLAMP(param_value(PARAMETER_NAMES[DEPTH], p_context, 0.7f), 0.0f, 1.0f), smoothing);
	const float delay = delay_smooth.next(CLAMP(param_value(PARAMETER_NAMES[DELAY], p_context, 0.001f), MIN_DELAY_SECONDS, MAX_DELAY_SECONDS), smoothing);
	// Clamped here as well, so a widened mod range can't make the loop unstable
	const float feedback = feedback_smooth.next(CLAMP(param_value(PARAMETER_NAMES[FEEDBACK], p_context, 0.5f), -MAX_FEEDBACK, MAX_FEEDBACK), smoothing);
	const float mix = mix_smooth.next(CLAMP(param_value(PARAMETER_NAMES[MIX], p_context, 0.5f), 0.0f, 1.0f), smoothing);
	const float phase_offset = phase_smooth.next(param_value(PARAMETER_NAMES[STEREO_PHASE], p_context, 0.25f), smoothing);

	const double phase = advance_lfo(rate);

	for (int channel = 0; channel < p_count; channel++) {
		DelayLine &line = lines[channel];
		// Starts at the bottom of the sweep
		const float sweep = 0.5f - 0.5f * lfo_sine(phase + 0.25 + (channel == 1 ? phase_offset : 0.0f));
		const float seconds = delay + depth * (MAX_DELAY_SECONDS - delay) * sweep;
		const float delayed = line.read_cubic(seconds * sample_rate);

		const float input = p_samples[channel];
		line.push(flush_denormal(input + delayed * feedback));
		p_samples[channel] = input * (1.0f - mix) + delayed * mix;
	}
}

void Flanger::reset() {
	ModulationEffect::reset();
	for (DelayLine &line : lines) {
		line.clear();
	}
	depth_smooth.reset();
	delay_smooth.reset();
	feedback_smooth.reset();
	mix_smooth.reset();
	phase_smooth.reset();
}

void Flanger::set_sample_rate(float p_sample_rate) {
	ModulationEffect::set_sample_rate(p_sample_rate);

	// Main thread only, before playback: reallocating here is allowed
	for (DelayLine &line : lines) {
		line.set_max_delay(DelayLine::samples_for(MAX_DELAY_SECONDS, sample_rate));
	}
	Flanger::reset();
}

float Flanger::get_tail_length() const {
	float delay_low = 0.0f;
	float delay_high = 0.0f;
	float depth_low = 0.0f;
	float depth_high = 0.0f;
	float feedback_low = 0.0f;
	float feedback_high = 0.0f;
	param_range(PARAMETER_NAMES[DELAY], 0.001f, delay_low, delay_high);
	param_range(PARAMETER_NAMES[DEPTH], 0.7f, depth_low, depth_high);
	param_range(PARAMETER_NAMES[FEEDBACK], 0.5f, feedback_low, feedback_high);

	// The longest delay of the sweep, and how often the loop repeats until -60 dB
	const float delay = CLAMP(delay_high, MIN_DELAY_SECONDS, MAX_DELAY_SECONDS);
	const float longest = delay + CLAMP(depth_high, 0.0f, 1.0f) * (MAX_DELAY_SECONDS - delay) + 2.0f / sample_rate;
	const float feedback = MIN(MAX(std::fabs(feedback_low), std::fabs(feedback_high)), MAX_FEEDBACK);
	if (feedback < 0.001f) {
		return longest;
	}
	return longest * (1.0f + std::log(0.001f) / std::log(feedback));
}

Ref<SynthAudioEffect> Flanger::duplicate() const {
	Ref<Flanger> copy = memnew(Flanger);
	return copy_into(copy);
}

} // namespace godot
