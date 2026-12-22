#ifndef OUTPUT_STAGE_H
#define OUTPUT_STAGE_H

#include <cmath>
#include <cstdint>
#include <cstring>

namespace godot {

// The last steps of the output path, shared by the live mix and the offline
// renderers. Plain inline functions: no allocation, no Godot calls.
namespace OutputStage {

// Level below which soft_clip() returns its input unchanged (about -2.5 dBFS).
constexpr float SOFT_CLIP_KNEE = 0.75f;
constexpr float MAX_HEADROOM_DB = 24.0f;
// A sample beyond this (+60 dBFS) comes from an unstable filter, not from a
// sound, and is treated like NaN.
constexpr float RUNAWAY_LIMIT = 1000.0f;

// True for NaN and +/-inf. Tests the exponent bits, so compiler float
// optimisations cannot remove it.
inline bool is_non_finite(float p_x) {
	uint32_t bits;
	std::memcpy(&bits, &p_x, sizeof(bits));
	return (bits & 0x7f800000u) == 0x7f800000u;
}

// True for NaN, inf and anything beyond RUNAWAY_LIMIT: one integer compare on
// the magnitude bits.
inline bool is_bad(float p_x) {
	uint32_t bits;
	uint32_t limit_bits;
	std::memcpy(&bits, &p_x, sizeof(bits));
	std::memcpy(&limit_bits, &RUNAWAY_LIMIT, sizeof(limit_bits));
	return (bits & 0x7fffffffu) > limit_bits;
}

// Replaces every bad sample (see is_bad) in the buffer with silence and returns
// how many there were. r_runaway, if given, is set when one of them was a
// finite value. The clean case is one branch-free pass.
inline int silence_bad_samples(float *p_buffer, int p_frames, bool *r_runaway = nullptr) {
	uint32_t any = 0;
	for (int i = 0; i < p_frames; i++) {
		any |= (uint32_t)is_bad(p_buffer[i]);
	}
	if (!any) {
		return 0;
	}
	int count = 0;
	for (int i = 0; i < p_frames; i++) {
		if (is_bad(p_buffer[i])) {
			if (r_runaway && !is_non_finite(p_buffer[i])) {
				*r_runaway = true;
			}
			p_buffer[i] = 0.0f;
			count++;
		}
	}
	return count;
}

// Linear up to the knee, then a tanh curve that approaches 1 and never passes
// it. Value and slope are continuous at the knee. No state, so no latency.
inline float soft_clip(float p_x) {
	const float magnitude = std::fabs(p_x);
	if (magnitude <= SOFT_CLIP_KNEE) {
		return p_x;
	}
	const float range = 1.0f - SOFT_CLIP_KNEE;
	return std::copysign(SOFT_CLIP_KNEE + range * std::tanh((magnitude - SOFT_CLIP_KNEE) / range), p_x);
}

// Linear factor for a headroom setting (exactly 1 for 0 dB).
inline float headroom_to_gain(float p_headroom_db) {
	return p_headroom_db == 0.0f ? 1.0f : std::pow(10.0f, -p_headroom_db / 20.0f);
}

// One output sample: headroom, then the output gain, then the limit.
//
// Soft clip limits at 1. The hard clamp limits at min(gain, 1): above unity
// gain the output never passes 1, and at or below it the result is bit
// identical to clamping to +/-1 first and applying the gain afterwards.
// r_limited counts the samples that had to be limited.
inline float limit(float p_x, float p_headroom_gain, float p_gain, bool p_soft_clip, int &r_limited) {
	const float y = p_x * p_headroom_gain * p_gain;
	if (p_soft_clip) {
		r_limited += std::fabs(y) > 1.0f ? 1 : 0;
		return soft_clip(y);
	}
	const float ceiling = p_gain < 1.0f ? p_gain : 1.0f;
	if (y > ceiling) {
		r_limited++;
		return ceiling;
	}
	if (y < -ceiling) {
		r_limited++;
		return -ceiling;
	}
	return y;
}

} // namespace OutputStage

} // namespace godot

#endif // OUTPUT_STAGE_H
