#ifndef REVERSE_DELAY_H
#define REVERSE_DELAY_H

#include "delay_effect.h"

namespace godot {

class ReverseDelay : public DelayEffect {
	GDCLASS(ReverseDelay, DelayEffect)

private:
	// The input is recorded into the inherited delay line, and each segment of
	// delay_time is played backwards while the next one is recorded.
	static constexpr float MIN_FADE_SECONDS = 0.002f; // No click at crossfade 0
	int segment_length = 0; // Latched at each segment start; 0 before the first
	int previous_length = 0;
	int position = 0; // In the current segment
	int fade_length = 1;

public:
	// Parameter names
	static const char *PARAM_DELAY_TIME;
	static const char *PARAM_FEEDBACK;
	static const char *PARAM_MIX;
	static const char *PARAM_CROSSFADE;

protected:
	static void _bind_methods();
	// Its own ranges for the properties it shares with DelayEffect.
	void _validate_property(PropertyInfo &p_property) const;
	int get_line_samples() const override;
	bool has_delay_beats() const override { return false; }
	void parameters_changed() override;

public:
	ReverseDelay();
	~ReverseDelay();

	float process_sample(float sample, const Ref<SynthNoteContext> &context) override;
	void reset() override;

	// A reversed sound can take twice as long as a plain echo to come out.
	float get_echo_gap() const override;

	// Resizes the reverse buffer for the new rate (main thread, before playback)
	void set_sample_rate(float p_sample_rate) override;

	float get_tail_length() const override;

	// Create a duplicate of this effect
	Ref<SynthAudioEffect> duplicate() const override;

	// Parameter accessors
	void set_crossfade_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_crossfade_parameter() const;

	void set_crossfade_base_value(float p_value);
	float get_crossfade_base_value() const;
};

} // namespace godot

#endif // REVERSE_DELAY_H
