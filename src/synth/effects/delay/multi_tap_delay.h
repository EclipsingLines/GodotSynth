#ifndef MULTI_TAP_DELAY_H
#define MULTI_TAP_DELAY_H

#include "../../core/modulated_parameter.h"
#include "../../core/synth_note_context.h"
#include "../synth_audio_effect.h"
#include "delay_line.h"
#include <vector>

namespace godot {

class MultiTapDelay : public SynthAudioEffect {
	GDCLASS(MultiTapDelay, SynthAudioEffect)

private:
	static constexpr float MAX_LINE_SECONDS = 5.0f;

	DelayLine line;
	// One per tap the taps parameter allows
	std::vector<DelayReadBias> tap_bias;

	void size_line();

	// Define multiple taps with different times and levels
	struct DelayTap {
		float delay_time;
		float level;
	};

	std::vector<DelayTap> taps;
	// What `taps` was built from, with its size. Only update_taps() writes it.
	float taps_base_delay = 0.0f;
	float taps_spread = 0.0f;
	float taps_decay = 0.0f;

public:
	// Parameter names
	static const char *PARAM_BASE_DELAY;
	static const char *PARAM_FEEDBACK;
	static const char *PARAM_MIX;
	static const char *PARAM_SPREAD;
	static const char *PARAM_TAPS;
	static const char *PARAM_DECAY;

protected:
	static void _bind_methods();
	void parameters_changed() override;

public:
	MultiTapDelay();
	virtual ~MultiTapDelay();

	float process_sample(float sample, const Ref<SynthNoteContext> &context) override;
	void reset() override;

	// Resizes the delay buffer for the new rate (main thread, before playback)
	void set_sample_rate(float p_sample_rate) override;

	// Returns the tail length based on delay time and feedback
	float get_tail_length() const override;
	float get_echo_gap() const override;
	bool can_mute_output() const override;

	// Create a duplicate of this effect
	Ref<SynthAudioEffect> duplicate() const override;

	// Parameter accessors
	void set_base_delay_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_base_delay_parameter() const;
	void set_base_delay_base_value(float p_value);
	float get_base_delay_base_value() const;

	void set_feedback_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_feedback_parameter() const;
	void set_feedback_base_value(float p_value);
	float get_feedback_base_value() const;

	void set_mix_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_mix_parameter() const;
	void set_mix_base_value(float p_value);
	float get_mix_base_value() const;

	void set_spread_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_spread_parameter() const;
	void set_spread_base_value(float p_value);
	float get_spread_base_value() const;

	void set_taps_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_taps_parameter() const;
	void set_taps_base_value(float p_value);
	float get_taps_base_value() const;

	void set_decay_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_decay_parameter() const;
	void set_decay_base_value(float p_value);
	float get_decay_base_value() const;

	// Update the taps based on current parameters
	void update_taps(float base_delay, float spread, int num_taps, float decay);
};

} // namespace godot

#endif // MULTI_TAP_DELAY_H
