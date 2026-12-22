#ifndef SHELF_FILTER_H
#define SHELF_FILTER_H

#include "filter_effect.h"
#include "filter_math.h"

namespace godot {

// A second order low or high shelf. The shelf is at `gain` dB, the other side at
// 0 dB, and the cutoff is the middle of the step (gain / 2 dB).
//
// Resonance 0..1 (values outside are clamped) sets Q = 0.707 + 3.293 *
// resonance. At 0.707 the step is as steep as it gets without overshoot; up to
// Q = 4 it gets steeper and adds a bump on one side of the cutoff and a dip on
// the other. It never self-oscillates.
class ShelfFilter : public FilterEffect {
	GDCLASS(ShelfFilter, FilterEffect)

private:
	filter_math::Svf core;
	// g, k and the output mix: m0 * input + m1 * band-pass + m2 * low-pass.
	filter_math::Glide<5> glide;
	// The values the coefficients were computed from; a sample rate of 0 means
	// none yet.
	float applied_cutoff = 0.0f;
	float applied_resonance = 0.0f;
	float applied_gain = 0.0f;
	float applied_rate = 0.0f;
	int applied_type = -1;

	void update_coefficients();

protected:
	static void _bind_methods();

public:
	static constexpr float Q_MIN = 0.707f;
	static constexpr float Q_RANGE = 3.293f;

	ShelfFilter();
	~ShelfFilter();

	float process_sample(float sample, const Ref<SynthNoteContext> &context) override;
	// A new note takes its coefficients at once instead of gliding to them.
	void note_start() override;
	void reset() override;

	// Set shelf type (low or high)
	void set_low_shelf();
	void set_high_shelf();
	bool is_low_shelf() const;
	// The "shelf_type" property, which saves the choice: 0 low, 1 high.
	void set_shelf_type(int p_type);
	int get_shelf_type() const;

	Ref<SynthAudioEffect> duplicate() const override;
};

} // namespace godot

#endif // SHELF_FILTER_H
