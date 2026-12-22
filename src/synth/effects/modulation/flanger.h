#ifndef FLANGER_H
#define FLANGER_H

#include "../delay/delay_line.h"
#include "modulation_effect.h"

namespace godot {

// A short swept delay (0.1 to 10 ms) with feedback, mixed with the input: a
// comb filter whose notches move.
class Flanger : public ModulationEffect {
	GDCLASS(Flanger, ModulationEffect)

	DelayLine lines[2]; // Left, right
	SmoothedValue depth_smooth;
	SmoothedValue delay_smooth;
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
		DEPTH, // Share of the range from delay up to MAX_DELAY_SECONDS that is swept
		DELAY, // Seconds, bottom of the sweep
		FEEDBACK,
		MIX,
		STEREO_PHASE, // LFO offset of the right channel, in cycles
		PARAMETER_COUNT
	};
	static constexpr float MIN_DELAY_SECONDS = 0.0001f;
	static constexpr float MAX_DELAY_SECONDS = 0.01f;
	static constexpr float MAX_FEEDBACK = 0.95f;
	static const char *const PARAMETER_NAMES[];

	Flanger();

	void reset() override;
	void set_sample_rate(float p_sample_rate) override;
	float get_tail_length() const override;
	Ref<SynthAudioEffect> duplicate() const override;
};

} // namespace godot

#endif // FLANGER_H
