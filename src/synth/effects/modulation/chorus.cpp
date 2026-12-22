#include "chorus.h"
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>

namespace godot {

const char *const Chorus::PARAMETER_NAMES[] = { "rate", "depth", "delay", "mix", "voices", "stereo_phase" };

void Chorus::_bind_methods() {
	ADD_MODULATION_PARAMETER("rate", RATE);
	ADD_MODULATION_PARAMETER("depth", DEPTH);
	ADD_MODULATION_PARAMETER("delay", DELAY);
	ADD_MODULATION_PARAMETER("mix", MIX);
	ADD_MODULATION_PARAMETER("voices", VOICES);
	ADD_MODULATION_PARAMETER("stereo_phase", STEREO_PHASE);
}

Chorus::Chorus() {
	add_range_parameter(PARAMETER_NAMES[RATE], 0.8f, 0.05f, 10.0f);
	add_range_parameter(PARAMETER_NAMES[DEPTH], 0.003f, 0.0f, 0.01f);
	add_range_parameter(PARAMETER_NAMES[DELAY], 0.015f, 0.005f, 0.03f);
	add_range_parameter(PARAMETER_NAMES[MIX], 0.5f, 0.0f, 1.0f);
	add_range_parameter(PARAMETER_NAMES[VOICES], 3.0f, 2.0f, 3.0f);
	add_range_parameter(PARAMETER_NAMES[STEREO_PHASE], 0.5f, 0.0f, 1.0f);
}

const char *const *Chorus::get_parameter_names(int &r_count) const {
	r_count = PARAMETER_COUNT;
	return PARAMETER_NAMES;
}

void Chorus::process_frame(float *p_samples, int p_count, const Ref<SynthNoteContext> &p_context) {
	const float rate = param_value(PARAMETER_NAMES[RATE], p_context, 0.8f);
	const float depth = depth_smooth.next(MAX(0.0f, param_value(PARAMETER_NAMES[DEPTH], p_context, 0.003f)), smoothing);
	const float delay = delay_smooth.next(MAX(0.0f, param_value(PARAMETER_NAMES[DELAY], p_context, 0.015f)), smoothing);
	const float mix = mix_smooth.next(CLAMP(param_value(PARAMETER_NAMES[MIX], p_context, 0.5f), 0.0f, 1.0f), smoothing);
	const float phase_offset = phase_smooth.next(param_value(PARAMETER_NAMES[STEREO_PHASE], p_context, 0.5f), smoothing);
	// The third voice fades in and out, so switching the count doesn't click
	const float voices = param_value(PARAMETER_NAMES[VOICES], p_context, 3.0f);
	// NaN stays NaN, which SmoothedValue skips
	const float third_target = std::isfinite(voices) ? (voices >= 2.5f ? 1.0f : 0.0f) : voices;
	const float third = third_voice_smooth.next(third_target, smoothing);

	const double phase = advance_lfo(rate);
	const float gains[3] = { 1.0f, 1.0f, third };

	for (int channel = 0; channel < p_count; channel++) {
		DelayLine &line = lines[channel];
		float wet = 0.0f;
		for (int voice = 0; voice < 3; voice++) {
			const double voice_phase = phase + voice / 3.0 + (channel == 1 ? phase_offset : 0.0f);
			const float seconds = delay + depth * (0.5f + 0.5f * lfo_sine(voice_phase));
			wet += gains[voice] * line.read_cubic(seconds * sample_rate);
		}
		wet /= 2.0f + third;

		const float input = p_samples[channel];
		line.push(input);
		p_samples[channel] = input * (1.0f - mix) + wet * mix;
	}
}

void Chorus::parameters_changed() {
	const float longest = MAX(0.0f, get_parameter_limit(PARAMETER_NAMES[DELAY], 0.03f)) + MAX(0.0f, get_parameter_limit(PARAMETER_NAMES[DEPTH], 0.01f));
	for (DelayLine &line : lines) {
		line.set_max_delay(DelayLine::samples_for(longest, sample_rate));
	}
}

void Chorus::reset() {
	ModulationEffect::reset();
	for (DelayLine &line : lines) {
		line.clear();
	}
	depth_smooth.reset();
	delay_smooth.reset();
	mix_smooth.reset();
	phase_smooth.reset();
	third_voice_smooth.reset();
}

void Chorus::set_sample_rate(float p_sample_rate) {
	ModulationEffect::set_sample_rate(p_sample_rate);

	// Main thread only, before playback: reallocating here is allowed
	parameters_changed();
	Chorus::reset();
}

float Chorus::get_tail_length() const {
	float low = 0.0f;
	float delay = 0.0f;
	float depth = 0.0f;
	param_range(PARAMETER_NAMES[DELAY], 0.015f, low, delay);
	param_range(PARAMETER_NAMES[DEPTH], 0.003f, low, depth);
	// Plus the two samples the interpolation reaches further back
	return MAX(0.0f, delay) + MAX(0.0f, depth) + 2.0f / sample_rate;
}

Ref<SynthAudioEffect> Chorus::duplicate() const {
	Ref<Chorus> copy = memnew(Chorus);
	return copy_into(copy);
}

} // namespace godot
