#ifndef BITCRUSH_DISTORTION_H
#define BITCRUSH_DISTORTION_H

#include "../synth_audio_effect.h"

namespace godot {

class BitcrushDistortion : public SynthAudioEffect {
	GDCLASS(BitcrushDistortion, SynthAudioEffect)

private:
	// Internal state
	float sample_hold = 0.0f;
	// Time the held value has lasted, in periods of the reduced sample rate.
	// 1 takes a new value, so the first sample is taken at once.
	double hold_phase = 1.0;

public:
	// Parameter names
	static const char *PARAM_DRIVE;
	static const char *PARAM_MIX;
	static const char *PARAM_OUTPUT_GAIN;
	static const char *PARAM_BIT_DEPTH;
	static const char *PARAM_SAMPLE_RATE;

protected:
	static void _bind_methods();

public:
	BitcrushDistortion();
	~BitcrushDistortion();

	void set_drive_base_value(float p_value);
	float get_drive_base_value() const;
	void set_mix_base_value(float p_value);
	float get_mix_base_value() const;
	void set_output_gain_base_value(float p_value);
	float get_output_gain_base_value() const;

	void set_bit_depth_base_value(float p_value);
	float get_bit_depth_base_value() const;
	void set_sample_rate_base_value(float p_value);
	float get_sample_rate_base_value() const;

	float process_sample(float sample, const Ref<SynthNoteContext> &context) override;
	void reset() override;
	float get_tail_length() const override;
	Ref<SynthAudioEffect> duplicate() const override;

	// Parameter accessors
	void set_drive_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_drive_parameter() const;

	void set_mix_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_mix_parameter() const;

	void set_output_gain_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_output_gain_parameter() const;

	void set_bit_depth_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_bit_depth_parameter() const;

	void set_sample_rate_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_sample_rate_parameter() const;
};

} // namespace godot

#endif // BITCRUSH_DISTORTION_H
