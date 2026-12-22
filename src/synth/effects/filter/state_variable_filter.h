#ifndef STATE_VARIABLE_FILTER_H
#define STATE_VARIABLE_FILTER_H

#include "filter_effect.h"
#include "filter_math.h"

namespace godot {

// The second order filter behind LowPassFilter, HighPassFilter and
// BandPassFilter (12 dB per octave, band-pass 6 dB per side).
//
// Resonance 0..1 (values outside are clamped) sets Q = 0.707 + 10 * resonance:
// 0.707 is flat (-3 dB at the cutoff), 10.707 is the top. The gain at the cutoff
// is Q for all three, so the low-pass and high-pass keep a passband of 1, and
// the band-pass peaks at Q. It never self-oscillates.
class StateVariableFilter : public FilterEffect {
	GDCLASS(StateVariableFilter, FilterEffect)

protected:
	filter_math::Svf core;
	float z1 = 0.0f;
	float z2 = 0.0f;
	// The values the coefficients were computed from; a sample rate of 0 means
	// none yet.
	float applied_cutoff = 0.0f;
	float applied_resonance = 0.0f;
	float applied_rate = 0.0f;
	// g and k
	filter_math::Glide<2> glide;

	static void _bind_methods();

public:
	static constexpr float Q_MIN = 0.707f;
	static constexpr float Q_RANGE = 10.0f;

	StateVariableFilter();
	~StateVariableFilter();

	float process_sample(float sample, const Ref<SynthNoteContext> &context) override;
	// A new note takes its coefficients at once instead of gliding to them.
	void note_start() override;
	void reset() override;

	Ref<SynthAudioEffect> duplicate() const override;
};

} // namespace godot

#endif // STATE_VARIABLE_FILTER_H
