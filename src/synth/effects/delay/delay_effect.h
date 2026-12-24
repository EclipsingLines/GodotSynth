#ifndef DELAY_EFFECT_H
#define DELAY_EFFECT_H

#include "../../core/modulated_parameter.h"
#include "../../core/synth_note_context.h"
#include "../synth_audio_effect.h"
#include "delay_line.h"

namespace godot {

class DelayEffect : public SynthAudioEffect {
	GDCLASS(DelayEffect, SynthAudioEffect)

protected:
	// The delay line, also used by ReverseDelay and CombFilterDelay. It holds
	// get_line_samples() samples.
	DelayLine line;

	// Line length needed for the current parameters and sample rate.
	virtual int get_line_samples() const;
	void parameters_changed() override;
	// The effects that extend this one keep to delay_time.
	virtual bool has_delay_beats() const { return true; }
	void _validate_property(PropertyInfo &p_property) const;

private:
	DelayReadBias read_bias;
	SyncedDelay synced;
	float delay_beats = 0.0f; // Above 0: the delay time, in beats
	// Out of line: the unsynced delay runs on every sample without it.
	_NO_INLINE_ float read_synced(const ModulatedParameter *p_time, const Ref<SynthNoteContext> &p_context);

public:
	// Parameter names
	static const char *PARAM_DELAY_TIME;
	static const char *PARAM_FEEDBACK;
	static const char *PARAM_MIX;

protected:
	static void _bind_methods();

public:
	DelayEffect();
	virtual ~DelayEffect();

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
};

} // namespace godot

#endif // DELAY_EFFECT_H
