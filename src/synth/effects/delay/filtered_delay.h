#ifndef FILTERED_DELAY_H
#define FILTERED_DELAY_H

#include "../../core/modulated_parameter.h"
#include "../../core/synth_note_context.h"
#include "../synth_audio_effect.h"
#include "delay_line.h"

namespace godot {

class FilteredDelay : public SynthAudioEffect {
	GDCLASS(FilteredDelay, SynthAudioEffect)

private:
	DelayLine line;
	DelayReadBias read_bias;

	int get_line_samples() const;

	// Filter state variables
	float lp_state = 0.0f;
	float hp_state = 0.0f;
	OnePoleCoefficient lp_coefficient;
	OnePoleCoefficient hp_coefficient;

public:
	// Parameter names
	static const char *PARAM_DELAY_TIME;
	static const char *PARAM_FEEDBACK;
	static const char *PARAM_MIX;
	static const char *PARAM_LP_FREQ;
	static const char *PARAM_HP_FREQ;
	static const char *PARAM_RESONANCE;

protected:
	static void _bind_methods();
	void parameters_changed() override;

public:
	FilteredDelay();
	virtual ~FilteredDelay();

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
	void set_delay_time_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_delay_time_parameter() const;
	void set_delay_time_base_value(float p_value);
	float get_delay_time_base_value() const;

	void set_feedback_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_feedback_parameter() const;
	void set_feedback_base_value(float p_value);
	float get_feedback_base_value() const;

	void set_mix_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_mix_parameter() const;
	void set_mix_base_value(float p_value);
	float get_mix_base_value() const;

	void set_lp_freq_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_lp_freq_parameter() const;
	void set_lp_freq_base_value(float p_value);
	float get_lp_freq_base_value() const;

	void set_hp_freq_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_hp_freq_parameter() const;
	void set_hp_freq_base_value(float p_value);
	float get_hp_freq_base_value() const;

	void set_resonance_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_resonance_parameter() const;
	void set_resonance_base_value(float p_value);
	float get_resonance_base_value() const;
};

} // namespace godot

#endif // FILTERED_DELAY_H
