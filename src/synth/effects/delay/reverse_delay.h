#ifndef REVERSE_DELAY_H
#define REVERSE_DELAY_H

#include "delay_effect.h"

namespace godot {

class ReverseDelay : public DelayEffect {
	GDCLASS(ReverseDelay, DelayEffect)

private:
	// The effect records into a loop of period_samples (in the inherited delay
	// line) and plays its first segment_samples backwards. The loop is at least
	// MIN_PERIOD_SECONDS long: how often a segment is recorded anew is part of
	// the effect's sound.
	static constexpr float MIN_PERIOD_SECONDS = 2.0f;
	int period_samples = 0;
	int segment_samples = 1; // Latched at each segment start
	int write_position = 0;
	int read_position = 0;
	bool is_recording = true;

	// The sample at p_position of the loop, relative to the delay line
	float &loop_at(int p_position);

public:
	// Parameter names
	static const char *PARAM_DELAY_TIME;
	static const char *PARAM_FEEDBACK;
	static const char *PARAM_MIX;
	static const char *PARAM_CROSSFADE;

protected:
	static void _bind_methods();
	int get_line_samples() const override;
	void parameters_changed() override;

public:
	ReverseDelay();
	~ReverseDelay();

	float process_sample(float sample, const Ref<SynthNoteContext> &context) override;
	void reset() override;

	// A sound can come back reversed up to twice the delay time later, one delay
	// more than the delay line this inherits from.
	float get_tail_length() const override;

	// Resizes the reverse buffer for the new rate (main thread, before playback)
	void set_sample_rate(float p_sample_rate) override;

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
