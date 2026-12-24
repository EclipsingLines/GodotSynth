#ifndef SYNTH_STRING_RESONATOR_H
#define SYNTH_STRING_RESONATOR_H

#include "../synth_audio_effect.h"
#include "delay_line.h"
#include <vector>

namespace godot {

// A Karplus-Strong string tuned to the note: the input excites a delay line
// whose length is one period of the pitch the engine publishes on the note
// context. In the loop are a first order all-pass for the fraction of the
// delay, a one pole low-pass (damping), a DC blocker and the loop gain.
//
// Tuning: the delay is what is left of the period after the phase delays of the
// low-pass and the DC blocker at the fundamental, and the all-pass coefficient
// is exact at the fundamental. So the fundamental is in tune at any damping.
//
// Decay: the loop gain makes the fundamental fall 60 dB in `decay` seconds,
// making up for what the two filters take from it. To keep that gain near 1,
// the low-pass never takes more than 1.9 % per period from the fundamental.
//
// Level: the input passes unchanged while the string is quieter than KNEE and
// fades out from there to twice KNEE. A struck string is not touched; a
// sustained input at the resonance, whose gain would be 1 / (1 - loop gain),
// settles near full scale. Only the input is limited, never the loop.
class SynthStringResonator : public SynthAudioEffect {
	GDCLASS(SynthStringResonator, SynthAudioEffect)

public:
	static const char *PARAM_DECAY;
	static const char *PARAM_DAMPING;
	static const char *PARAM_TRANSPOSE;
	static const char *PARAM_FINE;
	static const char *PARAM_POSITION;
	static const char *PARAM_MIX;

private:
	static constexpr int CONTROL_SAMPLES = 16;
	static constexpr float MIN_FREQUENCY = 20.0f;
	static constexpr float SMOOTHING_SECONDS = 0.005f; // Of pitch and parameters
	static constexpr float FADE_SECONDS = 0.004f; // The old string at a new note
	static constexpr float KNEE = 0.7f;
	// The all-pass delays by ALLPASS_MIN to ALLPASS_MIN + 1 samples.
	static constexpr float ALLPASS_MIN = 0.35f;

	// A value that reaches its target in one control step.
	struct Ramp {
		float value = 0.0f;
		float step = 0.0f;
		float target = 0.0f;

		void aim(float p_target, bool p_snap) {
			target = p_target;
			if (p_snap) {
				value = p_target;
			}
			step = (target - value) * (1.0f / CONTROL_SAMPLES);
		}
		void land() {
			value = target;
			step = 0.0f;
		}
	};

	DelayLine line;
	std::vector<float> fade; // What is left of the string before the last note
	// A note that takes over while the input still sounds: the input would step
	// into an empty string, and the string forgets how far it had faded the input
	// out. So the first value of the input is kept out of the new string, the old
	// string's input goes out from its last value, and the gain moves over, all
	// over as many samples as the old string fades.
	int join_at = 0;
	int join_end = 0;
	float join_open = 1.0f; // How open the input was before the note
	float join_offset = 0.0f; // The input's first value, kept out of the line
	float last_input = 0.0f;
	float last_open = 1.0f;
	int fade_at = 0;
	int fade_end = 0;

	Ramp delay; // Of the line and the all-pass, in samples
	Ramp loop_gain;
	Ramp tap_delay;
	Ramp tap_amount;
	Ramp mix;

	float allpass = 0.0f; // Coefficient
	float allpass_exact = 0.0f; // At the end of the ramp
	float allpass_offset = 0.0f; // Of the exact one from the usual approximation
	int whole = 0; // Samples read from the line, 0: none yet
	float allpass_state = 0.0f;
	float lowpass = 0.0f; // Coefficient
	float lowpass_state = 0.0f;
	float blocker = 0.0f; // Pole
	float blocker_in = 0.0f;
	float blocker_state = 0.0f;
	float level = 0.0f; // Peak of the string, for the input
	float level_keep = 0.0f;

	float pitch = 0.0f; // MIDI note number, smoothed
	float decay = 0.0f; // These are smoothed, as pitch is
	float damping = 0.0f;
	float position = 0.0f;
	float tapping = 0.0f; // How much of the second tap
	float blend = 1.0f; // mix, smoothed
	float smoothing = 0.0f; // What a smoothed value keeps of its distance per control step
	// What the coefficients were computed from.
	float applied_pitch = 0.0f;
	float applied_decay = 0.0f;
	float applied_damping = 0.0f;
	int control = 0; // Samples into the control step
	bool fresh = true; // Nothing to smooth from
	bool ringing = false; // The line holds something

	void update(const Ref<SynthNoteContext> &p_context);
	void tune(float p_pitch, float p_decay, float p_damping);
	// One sample of the string. p_input excites it. p_weight goes from 1 to 0
	// after a takeover, and p_offset of the input is heard but not put into the
	// line.
	float tick(float p_input, float p_offset = 0.0f, float p_weight = 0.0f);
	// Renders what the string would still play into the fade, and empties it.
	void fade_string();
	void clear_string();

protected:
	static void _bind_methods();

public:
	SynthStringResonator();

	float process_sample(float sample, const Ref<SynthNoteContext> &context) override;
	void reset() override;
	void note_start() override;
	void reset_for_seed() override;
	void set_sample_rate(float p_sample_rate) override;
	float get_tail_length() const override;
	float get_echo_gap() const override;
	bool can_mute_output() const override;
	bool follows_pitch() const override { return true; }
	Ref<SynthAudioEffect> duplicate() const override;

#define STRING_PARAMETER(m_name)                                        \
	void set_##m_name##_parameter(const Ref<ModulatedParameter> &param); \
	Ref<ModulatedParameter> get_##m_name##_parameter() const;            \
	void set_##m_name##_base_value(float p_value);                       \
	float get_##m_name##_base_value() const;
	STRING_PARAMETER(decay)
	STRING_PARAMETER(damping)
	STRING_PARAMETER(transpose)
	STRING_PARAMETER(fine)
	STRING_PARAMETER(position)
	STRING_PARAMETER(mix)
#undef STRING_PARAMETER
};

} // namespace godot

#endif // SYNTH_STRING_RESONATOR_H
