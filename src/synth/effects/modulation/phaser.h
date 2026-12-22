#ifndef PHASER_H
#define PHASER_H

#include "modulation_effect.h"

namespace godot {

// A cascade of 4 to 12 first order all-pass stages with a swept corner
// frequency and feedback, mixed with the input.
class Phaser : public ModulationEffect {
	GDCLASS(Phaser, ModulationEffect)

public:
	static constexpr int MIN_STAGES = 4;
	static constexpr int MAX_STAGES = 12;

private:
	float states[2][MAX_STAGES] = {};
	float feedback_state[2] = {};
	int active_stages = 0; // Stages that hold current signal
	SmoothedValue stage_smooth;
	SmoothedValue depth_smooth;
	SmoothedValue center_smooth;
	SmoothedValue feedback_smooth;
	SmoothedValue mix_smooth;
	SmoothedValue phase_smooth;

protected:
	static void _bind_methods();
	const char *const *get_parameter_names(int &r_count) const override;
	void process_frame(float *p_samples, int p_count, const Ref<SynthNoteContext> &p_context) override;

public:
	// Indices into PARAMETER_NAMES
	enum Parameter {
		RATE, // Hz
		DEPTH, // 1 sweeps two octaves either side of the center frequency
		CENTER_FREQUENCY, // Hz
		FEEDBACK,
		MIX,
		STAGES, // 4 to 12
		STEREO_PHASE, // LFO offset of the right channel, in cycles
		PARAMETER_COUNT
	};
	static constexpr float MAX_FEEDBACK = 0.95f;
	static const char *const PARAMETER_NAMES[];

	Phaser();

	void reset() override;
	void set_sample_rate(float p_sample_rate) override;
	float get_tail_length() const override;
	Ref<SynthAudioEffect> duplicate() const override;
};

} // namespace godot

#endif // PHASER_H
