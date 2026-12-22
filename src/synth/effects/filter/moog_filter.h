#ifndef MOOG_FILTER_H
#define MOOG_FILTER_H

#include "filter_effect.h"
#include "filter_math.h"

namespace godot {

// A four pole ladder low-pass (24 dB per octave, -12 dB at the cutoff with no
// resonance), solved without delay, with a soft clipper at its input.
//
// Resonance 0..1 (values outside are clamped) sets the feedback k = 4.2 *
// resonance. Self-oscillation starts at k = 4, resonance 0.952, at the cutoff;
// the clipper holds it (about 0.2 peak at resonance 1). The input is raised by
// 1 + k, so the passband stays at 1 and the gain at the cutoff is
// (1 + k) / (4 - k): -12 dB at resonance 0, +4 dB at 0.5, +17 dB at 0.8, less
// for loud signals. The resonant peak sits a little under the cutoff until the
// resonance is high (4 % under at 0.8, under 1 % from 0.93).
//
// Oversampling (1..4) runs the ladder that often per sample, on an input that
// moves in a straight line between samples, and keeps the last value. It lowers the aliasing of a driven filter; above about
// a quarter of the sample rate it costs some level.
class MoogFilter : public FilterEffect {
	GDCLASS(MoogFilter, FilterEffect)

public:
	static const char *PARAM_OVERSAMPLING;

private:
	// Integrator states of the four stages.
	float stage[4] = { 0.0f, 0.0f, 0.0f, 0.0f };
	float previous_input = 0.0f;

	// G = g / (1 + g) and the feedback k, and the values they were computed from
	// (a sample rate of 0 means none yet).
	filter_math::Glide<2> glide;
	float applied_cutoff = 0.0f;
	float applied_resonance = 0.0f;
	int applied_oversampling = 0;
	float applied_rate = 0.0f;

protected:
	static void _bind_methods();

public:
	MoogFilter();
	~MoogFilter();

	float process_sample(float sample, const Ref<SynthNoteContext> &context) override;
	// A new note takes its coefficients at once instead of gliding to them.
	void note_start() override;
	void reset() override;

	// Oversampling parameter accessors
	void set_oversampling_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_oversampling_parameter() const;
	void set_oversampling_base_value(float p_value);
	float get_oversampling_base_value() const;

	Ref<SynthAudioEffect> duplicate() const override;
};

} // namespace godot

#endif // MOOG_FILTER_H
