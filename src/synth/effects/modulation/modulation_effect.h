#ifndef MODULATION_EFFECT_H
#define MODULATION_EFFECT_H

#include "../synth_audio_effect.h"
#include <cmath>

namespace godot {

// A value that glides to its target through two one-pole stages (10 ms each),
// so that changing a parameter neither clicks nor kinks the pitch. The first
// target after reset() is taken as is. A target that isn't finite is skipped, so
// a NaN parameter can't stick in the state: the value stays where it is (0 if
// there was no finite target yet).
struct SmoothedValue {
	float first = 0.0f;
	float value = 0.0f;
	bool primed = false;

	float next(float p_target, float p_coeff) {
		if (!std::isfinite(p_target)) {
			return value;
		}
		if (!primed) {
			first = p_target;
			value = p_target;
			primed = true;
		} else {
			first += (p_target - first) * p_coeff;
			value += (first - value) * p_coeff;
		}
		return value;
	}
	void reset() {
		first = 0.0f;
		value = 0.0f;
		primed = false;
	}
};

// Common part of chorus, flanger and phaser: stereo processing with one LFO
// whose phase is offset on the right channel, and the parameter plumbing.
class ModulationEffect : public SynthAudioEffect {
	GDCLASS(ModulationEffect, SynthAudioEffect)

	double lfo_phase = 0.0; // In cycles, 0 to 1

protected:
	static void _bind_methods();

	float smoothing = 1.0f; // SmoothedValue coefficient at sample_rate

	// The names of the effect's parameters, in property index order.
	virtual const char *const *get_parameter_names(int &r_count) const {
		r_count = 0;
		return nullptr;
	}

	void add_range_parameter(const char *p_name, float p_base, float p_min, float p_max);
	// Current value of a parameter (audio thread).
	float param_value(const char *p_name, const Ref<SynthNoteContext> &p_context, float p_fallback) const;
	// The range the parameter can take from here on, for get_tail_length():
	// its mod range if it has a mod source, otherwise just its base value.
	void param_range(const char *p_name, float p_fallback, float &r_low, float &r_high) const;

	// Returns the LFO phase for this frame and advances it.
	double advance_lfo(float p_rate);
	static float lfo_sine(double p_cycles) { return static_cast<float>(std::sin(p_cycles * 6.283185307179586)); }
	static float flush_denormal(float p_value) { return std::fabs(p_value) < 1.0e-18f ? 0.0f : p_value; }

	// Processes one frame in place: p_count is 1 (mono) or 2 (left, right).
	virtual void process_frame(float *p_samples, int p_count, const Ref<SynthNoteContext> &p_context) {}
	// Copies parameters and sample rate into p_copy, for duplicate().
	Ref<SynthAudioEffect> copy_into(const Ref<ModulationEffect> &p_copy) const;

public:
	ModulationEffect();

	float process_sample(float sample, const Ref<SynthNoteContext> &context) override;
	bool is_stereo() const override { return true; }
	void process_stereo(float &left, float &right, const Ref<SynthNoteContext> &context) override;
	void reset() override;
	void set_sample_rate(float p_sample_rate) override;

	void set_indexed_parameter(int p_index, const Ref<ModulatedParameter> &p_param);
	Ref<ModulatedParameter> get_indexed_parameter(int p_index) const;
};

} // namespace godot

// Adds the property "<name>_parameter" for entry p_index of get_parameter_names().
#define ADD_MODULATION_PARAMETER(m_name, m_index) \
	ADD_PROPERTYI(PropertyInfo(Variant::OBJECT, m_name "_parameter", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"), "set_indexed_parameter", "get_indexed_parameter", m_index)

#endif // MODULATION_EFFECT_H
