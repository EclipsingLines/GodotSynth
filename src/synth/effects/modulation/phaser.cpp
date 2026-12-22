#include "phaser.h"
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>

namespace godot {

const char *const Phaser::PARAMETER_NAMES[] = { "rate", "depth", "center_frequency", "feedback", "mix", "stages", "stereo_phase" };

// The swept corner frequency stays in this range (and below 0.45 * sample rate)
static const float MIN_CORNER_HZ = 20.0f;
static const float SWEEP_OCTAVES = 2.0f; // Either side of the center at depth 1

void Phaser::_bind_methods() {
	ADD_MODULATION_PARAMETER("rate", RATE);
	ADD_MODULATION_PARAMETER("depth", DEPTH);
	ADD_MODULATION_PARAMETER("center_frequency", CENTER_FREQUENCY);
	ADD_MODULATION_PARAMETER("feedback", FEEDBACK);
	ADD_MODULATION_PARAMETER("mix", MIX);
	ADD_MODULATION_PARAMETER("stages", STAGES);
	ADD_MODULATION_PARAMETER("stereo_phase", STEREO_PHASE);
}

Phaser::Phaser() {
	add_range_parameter(PARAMETER_NAMES[RATE], 0.4f, 0.01f, 10.0f);
	add_range_parameter(PARAMETER_NAMES[DEPTH], 0.7f, 0.0f, 1.0f);
	add_range_parameter(PARAMETER_NAMES[CENTER_FREQUENCY], 800.0f, 50.0f, 8000.0f);
	add_range_parameter(PARAMETER_NAMES[FEEDBACK], 0.3f, -MAX_FEEDBACK, MAX_FEEDBACK);
	add_range_parameter(PARAMETER_NAMES[MIX], 0.5f, 0.0f, 1.0f);
	add_range_parameter(PARAMETER_NAMES[STAGES], 6.0f, MIN_STAGES, MAX_STAGES);
	add_range_parameter(PARAMETER_NAMES[STEREO_PHASE], 0.25f, 0.0f, 1.0f);
}

const char *const *Phaser::get_parameter_names(int &r_count) const {
	r_count = PARAMETER_COUNT;
	return PARAMETER_NAMES;
}

void Phaser::process_frame(float *p_samples, int p_count, const Ref<SynthNoteContext> &p_context) {
	const float rate = param_value(PARAMETER_NAMES[RATE], p_context, 0.4f);
	const float depth = depth_smooth.next(CLAMP(param_value(PARAMETER_NAMES[DEPTH], p_context, 0.7f), 0.0f, 1.0f), smoothing);
	const float center = center_smooth.next(MAX(MIN_CORNER_HZ, param_value(PARAMETER_NAMES[CENTER_FREQUENCY], p_context, 800.0f)), smoothing);
	// Clamped here as well, so a widened mod range can't make the loop unstable
	const float feedback = feedback_smooth.next(CLAMP(param_value(PARAMETER_NAMES[FEEDBACK], p_context, 0.3f), -MAX_FEEDBACK, MAX_FEEDBACK), smoothing);
	const float mix = mix_smooth.next(CLAMP(param_value(PARAMETER_NAMES[MIX], p_context, 0.5f), 0.0f, 1.0f), smoothing);
	const float phase_offset = phase_smooth.next(param_value(PARAMETER_NAMES[STEREO_PHASE], p_context, 0.25f), smoothing);
	// The stage count glides to a new setting like the other parameters, and in
	// between the outputs after the two nearest counts are crossfaded, so
	// changing it doesn't click. NaN passes through round and CLAMP and is
	// skipped by SmoothedValue.
	const float wanted = CLAMP(Math::round(param_value(PARAMETER_NAMES[STAGES], p_context, 6.0f)), static_cast<float>(MIN_STAGES), static_cast<float>(MAX_STAGES));
	float position = stage_smooth.next(wanted, smoothing);
	// Float rounding stops the glide just short of the target
	if (std::fabs(position - wanted) < 0.01f) {
		position = wanted;
	}
	position = CLAMP(position, static_cast<float>(MIN_STAGES), static_cast<float>(MAX_STAGES));
	const int whole = static_cast<int>(position);
	const float blend = position - static_cast<float>(whole);
	const int stages = blend > 0.0f ? whole + 1 : whole;

	// Stages that were switched off hold old signal: clear them before reuse
	for (int i = active_stages; i < stages; i++) {
		states[0][i] = 0.0f;
		states[1][i] = 0.0f;
	}
	active_stages = stages;

	const double phase = advance_lfo(rate);

	for (int channel = 0; channel < p_count; channel++) {
		const float sweep = lfo_sine(phase + (channel == 1 ? phase_offset : 0.0f));
		const float corner = CLAMP(center * std::pow(2.0f, SWEEP_OCTAVES * depth * sweep), MIN_CORNER_HZ, 0.45f * sample_rate);
		const float tangent = std::tan(static_cast<float>(Math::PI) * corner / sample_rate);
		const float k = (tangent - 1.0f) / (tangent + 1.0f);
		const float c = std::sqrt(1.0f - k * k);

		const float input = p_samples[channel];
		float signal = input + feedback * feedback_state[channel];
		float fewer = signal; // Output after `whole` stages
		for (int i = 0; i < stages; i++) {
			// First order all-pass in normalized lattice form: each step is a
			// rotation, so sweeping k can't add energy.
			float &state = states[channel][i];
			const float out = k * signal + c * state;
			state = flush_denormal(c * signal - k * state);
			signal = out;
			if (i == whole - 1) {
				fewer = signal;
			}
		}
		// A mix of two all-pass outputs: no louder than them, so the feedback
		// stays bounded. With blend 0, fewer is signal.
		signal = fewer + (signal - fewer) * blend;
		feedback_state[channel] = flush_denormal(signal);
		p_samples[channel] = input * (1.0f - mix) + signal * mix;
	}
}

void Phaser::reset() {
	ModulationEffect::reset();
	for (int channel = 0; channel < 2; channel++) {
		feedback_state[channel] = 0.0f;
	}
	active_stages = 0; // process_frame clears the stages it enables
	stage_smooth.reset();
	depth_smooth.reset();
	center_smooth.reset();
	feedback_smooth.reset();
	mix_smooth.reset();
	phase_smooth.reset();
}

void Phaser::set_sample_rate(float p_sample_rate) {
	ModulationEffect::set_sample_rate(p_sample_rate);
	Phaser::reset();
}

float Phaser::get_tail_length() const {
	float depth_low = 0.0f;
	float depth_high = 0.0f;
	float center_low = 0.0f;
	float center_high = 0.0f;
	float feedback_low = 0.0f;
	float feedback_high = 0.0f;
	float stages_low = 0.0f;
	float stages_high = 0.0f;
	param_range(PARAMETER_NAMES[DEPTH], 0.7f, depth_low, depth_high);
	param_range(PARAMETER_NAMES[CENTER_FREQUENCY], 800.0f, center_low, center_high);
	param_range(PARAMETER_NAMES[FEEDBACK], 0.3f, feedback_low, feedback_high);
	param_range(PARAMETER_NAMES[STAGES], 6.0f, stages_low, stages_high);

	// One pass through the cascade takes its group delay, longest at the lowest
	// corner frequency (2 * stages / (2 pi f) near DC). The feedback repeats it
	// until -60 dB; two more passes cover the cascade's own ring-out.
	const float corner = MAX(MIN_CORNER_HZ, center_low * std::pow(2.0f, -SWEEP_OCTAVES * CLAMP(depth_high, 0.0f, 1.0f)));
	const float stages = CLAMP(std::round(stages_high), static_cast<float>(MIN_STAGES), static_cast<float>(MAX_STAGES));
	const float pass = stages / (static_cast<float>(Math::PI) * corner);
	const float feedback = MIN(MAX(std::fabs(feedback_low), std::fabs(feedback_high)), MAX_FEEDBACK);
	const float repeats = feedback < 0.001f ? 0.0f : std::log(0.001f) / std::log(feedback);
	return pass * (2.0f + repeats);
}

Ref<SynthAudioEffect> Phaser::duplicate() const {
	Ref<Phaser> copy = memnew(Phaser);
	return copy_into(copy);
}

} // namespace godot
