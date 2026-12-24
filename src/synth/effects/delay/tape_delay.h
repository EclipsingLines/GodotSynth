#ifndef TAPE_DELAY_H
#define TAPE_DELAY_H

#include "../../core/modulated_parameter.h"
#include "../../core/synth_note_context.h"
#include "../synth_audio_effect.h"
#include "delay_line.h"

namespace godot {

class TapeDelay : public SynthAudioEffect {
	GDCLASS(TapeDelay, SynthAudioEffect)

private:
	DelayLine line;
	SyncedDelay synced;
	float delay_beats = 0.0f; // Above 0: the delay time, in beats

	int get_line_samples() const;

	float last_delay_time = 0.5f; // Track previous delay time for smooth transitions

	// Low/high pass filter state variables
	float lp_state = 0.0f;
	float hp_state = 0.0f;
	OnePoleCoefficient lp_coefficient;
	OnePoleCoefficient hp_coefficient;

	// Wow and flutter LFO
	float wow_phase = 0.0f;

public:
	// Parameter names
	static const char *PARAM_DELAY_TIME;
	static const char *PARAM_FEEDBACK;
	static const char *PARAM_MIX;
	static const char *PARAM_SATURATION;
	static const char *PARAM_WOW_AMOUNT;
	static const char *PARAM_FILTERING;

protected:
	static void _bind_methods();
	void parameters_changed() override;

public:
	TapeDelay();
	virtual ~TapeDelay();

	float process_sample(float sample, const Ref<SynthNoteContext> &context) override;
	void reset() override;

	// Resizes the delay buffer for the new rate (main thread, before playback)
	void set_sample_rate(float p_sample_rate) override;

	// Returns the tail length based on delay time and feedback
	float get_tail_length() const override;
	float get_echo_gap() const override;
	bool can_mute_output() const override;

	// The delay time in beats of the stream's tempo; 0 uses delay_time.
	void set_delay_beats(float p_beats);
	float get_delay_beats() const { return delay_beats; }
	// delay_time, or with delay_beats the longest it gets at the current tempo.
	float get_delay_reach(float p_fallback) const;

	// Create a duplicate of this effect
	Ref<SynthAudioEffect> duplicate() const override;

	// Parameter accessors
	void set_delay_time_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_delay_time_parameter() const;

	void set_feedback_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_feedback_parameter() const;

	void set_mix_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_mix_parameter() const;

	void set_saturation_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_saturation_parameter() const;

	void set_wow_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_wow_parameter() const;

	void set_filtering_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_filtering_parameter() const;

	void set_delay_time_base_value(float p_value);
	float get_delay_time_base_value() const;

	void set_feedback_base_value(float p_value);
	float get_feedback_base_value() const;

	void set_mix_base_value(float p_value);
	float get_mix_base_value() const;

	void set_saturation_base_value(float p_value);
	float get_saturation_base_value() const;

	void set_wow_base_value(float p_value);
	float get_wow_base_value() const;

	void set_filtering_base_value(float p_value);
	float get_filtering_base_value() const;
};

} // namespace godot

#endif // TAPE_DELAY_H
