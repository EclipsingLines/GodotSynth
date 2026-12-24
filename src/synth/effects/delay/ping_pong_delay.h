#ifndef PING_PONG_DELAY_H
#define PING_PONG_DELAY_H

#include "../../core/modulated_parameter.h"
#include "../../core/synth_note_context.h"
#include "../synth_audio_effect.h"
#include "delay_line.h"

namespace godot {

class PingPongDelay : public SynthAudioEffect {
	GDCLASS(PingPongDelay, SynthAudioEffect)

private:
	// Two delay lines for the ping-pong effect. The second one is longer by the
	// largest offset.
	DelayLine line_1;
	DelayLine line_2;
	DelayReadBias bias_1;
	DelayReadBias bias_2;
	SyncedDelay synced_1;
	SyncedDelay synced_2;
	float delay_beats = 0.0f; // Above 0: the delay time, in beats

	void size_lines();

public:
	// Parameter names
	static const char *PARAM_DELAY_TIME;
	static const char *PARAM_FEEDBACK;
	static const char *PARAM_MIX;
	static const char *PARAM_CROSS_FEEDBACK;
	static const char *PARAM_OFFSET;

protected:
	static void _bind_methods();
	void parameters_changed() override;

public:
	PingPongDelay();
	virtual ~PingPongDelay();

	float process_sample(float sample, const Ref<SynthNoteContext> &context) override;
	void reset() override;

	// True stereo in the master chain: the first delay line feeds the left
	// output, the second the right, so the echoes bounce between the sides.
	bool is_stereo() const override;
	void process_stereo(float &left, float &right, const Ref<SynthNoteContext> &context) override;

private:
	struct Settings {
		float delay_time = 0.4f;
		float feedback = 0.4f;
		float mix = 0.5f;
		float cross_feedback = 0.7f;
		float offset = 0.5f;
		float modulation = 0.0f; // Added to a synced delay time, in seconds
	};
	Settings read_settings(const Ref<SynthNoteContext> &context) const;
	// Advances both delay lines by one sample and returns their outputs.
	void step(float input, const Settings &s, float &delayed_1, float &delayed_2);

public:

	// Resizes the delay buffers for the new rate (main thread, before playback)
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

	void set_cross_feedback_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_cross_feedback_parameter() const;

	void set_offset_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_offset_parameter() const;

	void set_delay_time_base_value(float p_value);
	float get_delay_time_base_value() const;

	void set_feedback_base_value(float p_value);
	float get_feedback_base_value() const;

	void set_mix_base_value(float p_value);
	float get_mix_base_value() const;

	void set_cross_feedback_base_value(float p_value);
	float get_cross_feedback_base_value() const;

	void set_offset_base_value(float p_value);
	float get_offset_base_value() const;
};

} // namespace godot

#endif // PING_PONG_DELAY_H
