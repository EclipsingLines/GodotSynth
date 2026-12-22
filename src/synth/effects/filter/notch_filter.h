#ifndef NOTCH_FILTER_H
#define NOTCH_FILTER_H

#include "state_variable_filter.h"

namespace godot {

// A second order notch: silent at the cutoff, level 1 far below and above it.
//
// Q = (1 + 9 * resonance) / (2 * bandwidth). Bandwidth (0.1 narrow .. 2 wide,
// default 0.5, so Q = 1) sets the width of the notch, and resonance 0..1
// (values outside are clamped) makes it up to ten times narrower. The level
// never exceeds 1 in the steady state, and it never self-oscillates.
class NotchFilter : public StateVariableFilter {
	GDCLASS(NotchFilter, StateVariableFilter)

public:
	// Parameter names
	static constexpr const char *PARAM_BANDWIDTH = "bandwidth";

private:
	float applied_bandwidth = 0.0f;

protected:
	static void _bind_methods();

public:
	NotchFilter();
	~NotchFilter();

	float process_sample(float sample, const Ref<SynthNoteContext> &context) override;

	// Parameter accessors
	void set_bandwidth_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_bandwidth_parameter() const;
	void set_bandwidth_base_value(float p_value);
	float get_bandwidth_base_value() const;

	Ref<SynthAudioEffect> duplicate() const override;
};

} // namespace godot

#endif // NOTCH_FILTER_H
