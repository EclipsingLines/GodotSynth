#ifndef STEINER_PARKER_FILTER_H
#define STEINER_PARKER_FILTER_H

#include "filter_effect.h"
#include "filter_math.h"

namespace godot {

// A resonant second order filter (12 dB per octave) with a drive stage.
//
// Resonance 0..1 (values outside are clamped) sets Q = 0.707 + 10 * resonance,
// as in LowPassFilter; the gain at the cutoff is Q and the passband is 1. It
// never self-oscillates. Drive 0..1 clips the input, tanh(x * (1 + 5 drive)) /
// (1 + 5 drive), and adds damping as the resonance gets loud, so that a driven
// peak is lower than a quiet one.
class SteinerParkerFilter : public FilterEffect {
	GDCLASS(SteinerParkerFilter, FilterEffect)
public:
	static const char *PARAM_DRIVE;

private:
	// Integrator states, and the last band-pass value, which sets the extra
	// damping of a driven filter.
	float s1 = 0.0f;
	float s2 = 0.0f;
	float band = 0.0f;

	// g and the damping, and the values they were computed from (a sample rate of
	// 0 means none yet).
	filter_math::Glide<2> glide;
	float applied_cutoff = 0.0f;
	float applied_resonance = 0.0f;
	float applied_rate = 0.0f;

protected:
	static void _bind_methods();

public:
	SteinerParkerFilter();
	~SteinerParkerFilter();

	float process_sample(float sample, const Ref<SynthNoteContext> &context) override;
	// A new note takes its coefficients at once instead of gliding to them.
	void note_start() override;
	void reset() override;

	// Low pass, high pass, band pass or notch (FilterType 0..3).
	void set_filter_type(int p_type);
	int get_filter_type() const;

	// Drive parameter accessors
	void set_drive_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_drive_parameter() const;
	void set_drive_base_value(float p_value);
	float get_drive_base_value() const;

	Ref<SynthAudioEffect> duplicate() const override;
};

} // namespace godot

#endif // STEINER_PARKER_FILTER_H
