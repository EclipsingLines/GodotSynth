#ifndef MS20_FILTER_H
#define MS20_FILTER_H

#include "filter_effect.h"
#include "filter_math.h"

namespace godot {

// A resonant second order low-pass (12 dB per octave) in the manner of the MS-20:
// a damped filter with positive feedback through a soft clipper.
//
// Resonance 0..1 (values outside are clamped) sets the small signal damping
// 1 / Q = 1.414 * (1 - resonance / 0.95): Q = 0.707 (flat) at 0, 1.5 at 0.5,
// 13 at 0.9. The gain at the cutoff is Q, the passband is 1. Self-oscillation
// starts at resonance 0.95, at the cutoff; the clipper holds it (about 0.4 peak
// at resonance 1, 0.6 at high cutoffs) and lowers the peak of loud signals. Saturation drives a
// second clipper on the input, tanh(x * saturation) / saturation.
class MS20Filter : public FilterEffect {
	GDCLASS(MS20Filter, FilterEffect)
public:
	static const char *PARAM_SATURATION;

private:
	// Integrator states, and the last band-pass value, which sets how far the
	// feedback clipper is in.
	float s1 = 0.0f;
	float s2 = 0.0f;
	float band = 0.0f;

	// g and the feedback, and the values they were computed from (a sample rate
	// of 0 means none yet).
	filter_math::Glide<2> glide;
	float applied_cutoff = 0.0f;
	float applied_resonance = 0.0f;
	float applied_rate = 0.0f;

	// Saturation function
	float saturate(float x, float p_saturation) const;

protected:
	static void _bind_methods();

public:
	MS20Filter();
	~MS20Filter();

	float process_sample(float sample, const Ref<SynthNoteContext> &context) override;
	// A new note takes its coefficients at once instead of gliding to them.
	void note_start() override;
	void reset() override;

	// Saturation parameter accessors
	void set_saturation_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_saturation_parameter() const;
	void set_saturation_base_value(float p_value);
	float get_saturation_base_value() const;

	Ref<SynthAudioEffect> duplicate() const override;
};

} // namespace godot

#endif // MS20_FILTER_H
