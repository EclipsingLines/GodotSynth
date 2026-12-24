#ifndef SYNTH_MOD_PLACE_H
#define SYNTH_MOD_PLACE_H

#include <godot_cpp/core/defs.hpp>

namespace godot {

// How far a source with a rate has got: note time times the rate. A rate that
// changes while it plays keeps the place, as the LFO's follow_rate() does.
// Audio thread; one per copy of a source.
struct SynthModPlace {
	float used_rate = -1.0f; // Negative before the first value
	double shift = 0.0;
	double last_time = 0.0;

	double at(double p_time, float p_rate) {
		if (unlikely(p_time < last_time)) {
			reset(); // note_on again on the same context
		}
		last_time = p_time;
		if (unlikely(used_rate != p_rate)) {
			if (used_rate >= 0.0f) {
				shift += p_time * ((double)used_rate - (double)p_rate);
			}
			used_rate = p_rate;
		}
		const double place = p_time * p_rate + shift;
		return place > 0.0 ? place : 0.0;
	}

	void reset() {
		used_rate = -1.0f;
		shift = 0.0;
		last_time = 0.0;
	}
};

} // namespace godot

#endif // SYNTH_MOD_PLACE_H
