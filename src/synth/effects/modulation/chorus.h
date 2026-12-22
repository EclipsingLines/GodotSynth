#ifndef CHORUS_H
#define CHORUS_H

#include "../delay/delay_line.h"
#include "modulation_effect.h"

namespace godot {

// Two or three delayed copies of the signal whose delay times sweep slowly,
// each a third of an LFO cycle apart. Meant for the master chain; per voice
// every voice runs its own copy.
class Chorus : public ModulationEffect {
	GDCLASS(Chorus, ModulationEffect)

	DelayLine lines[2]; // Left, right
	SmoothedValue depth_smooth;
	SmoothedValue delay_smooth;
	SmoothedValue mix_smooth;
	SmoothedValue phase_smooth;
	SmoothedValue third_voice_smooth;

protected:
	static void _bind_methods();
	const char *const *get_parameter_names(int &r_count) const override;
	void process_frame(float *p_samples, int p_count, const Ref<SynthNoteContext> &p_context) override;
	void parameters_changed() override;

public:
	// Indices into PARAMETER_NAMES
	enum Parameter {
		RATE, // Hz
		DEPTH, // Seconds added to the delay at the top of the sweep
		DELAY, // Seconds, bottom of the sweep
		MIX,
		VOICES, // 2 or 3
		STEREO_PHASE, // LFO offset of the right channel, in cycles
		PARAMETER_COUNT
	};
	static const char *const PARAMETER_NAMES[];

	Chorus();

	void reset() override;
	void set_sample_rate(float p_sample_rate) override;
	float get_tail_length() const override;
	Ref<SynthAudioEffect> duplicate() const override;
};

} // namespace godot

#endif // CHORUS_H
