#ifndef FILTER_EFFECT_H
#define FILTER_EFFECT_H

#include "../../core/modulated_parameter.h"
#include "../../core/synth_note_context.h"
#include "../synth_audio_effect.h"
#include <cmath>

namespace godot {

// Filter types enum
enum FilterType {
	LOWPASS,
	HIGHPASS,
	BANDPASS,
	NOTCH,
	PEAK,
	LOWSHELF,
	HIGHSHELF
};

class FilterEffect : public SynthAudioEffect {
	GDCLASS(FilterEffect, SynthAudioEffect)

private:
	// Filter state variables
	float z1, z2;
	FilterType filter_type;

	float key_tracking = 0.0f;
	// The factor of key_tracking for a pitch, computed again when either changes.
	float key_pitch = 60.0f;
	float key_amount = 0.0f;
	float key_factor = 1.0f;

	// Parameter names
public:
	static const char *PARAM_CUTOFF;
	static const char *PARAM_RESONANCE;
	static const char *PARAM_GAIN; // For shelf and peak filters
protected:
	static void _bind_methods();

	// Audio thread: the cutoff in Hz for this note: the parameter's value moved
	// with the pitch by key_tracking. Every filter with a cutoff reads it here.
	float read_cutoff(const ModulatedParameter *p_param, const Ref<SynthNoteContext> &p_context) {
		float cutoff = p_param->get_value(p_context);
		if (p_context.is_valid()) {
			cutoff *= p_context->tone_factor; // vary_tone
		}
		if (key_tracking == 0.0f) {
			return cutoff;
		}
		const float pitch = p_context->get_sounding_note();
		if (pitch != key_pitch || key_tracking != key_amount) {
			key_pitch = pitch;
			key_amount = key_tracking;
			key_factor = std::pow(2.0f, (pitch - 60.0f) / 12.0f * key_tracking);
		}
		return cutoff * key_factor;
	}

public:
	FilterEffect();
	virtual ~FilterEffect();

	// Make process_sample pure virtual to force derived classes to implement it
	virtual float process_sample(float sample, const Ref<SynthNoteContext> &context) override { return 0.0f; }
	virtual void reset() override;

	// 0: the cutoff stays; 1: it moves an octave with each octave from note 60.
	void set_key_tracking(float p_amount);
	float get_key_tracking() const { return key_tracking; }
	bool follows_pitch() const override { return key_tracking != 0.0f; }

	// Filter type
	void set_filter_type(int type);
	int get_filter_type() const;

	// Direct parameter accessors
	void set_cutoff_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_cutoff_parameter() const;

	void set_resonance_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_resonance_parameter() const;

	void set_gain_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_gain_parameter() const;

	// Base value accessors
	void set_cutoff_base_value(float p_value);
	float get_cutoff_base_value() const;

	void set_resonance_base_value(float p_value);
	float get_resonance_base_value() const;

	void set_gain_base_value(float p_value);
	float get_gain_base_value() const;
};

} // namespace godot

#endif // FILTER_EFFECT_H
