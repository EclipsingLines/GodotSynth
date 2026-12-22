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
// A sample louder than this (+160 dBFS) can only be a filter that has run away.
// The loudest stable patches measured: built-in presets peak under 4, resonant
// filters under 15, one +24 dB shelf at 251, three stacked at about 1e7.
constexpr float RUNAWAY_LIMIT = 1.0e8f;
// No stable effect raises the peak this much (+60 dB) over the largest input it
// has had since its reset (not the current block's: echoes outlast their input).
// The largest measured is a +24 dB shelf at 251. A voice with an effect that
// does is probably climbing towards RUNAWAY_LIMIT.
constexpr float STEEP_GAIN = 1000.0f;

// True for NaN and +/-inf. Tests the exponent bits, so compiler float
// optimisations cannot remove it.
inline bool is_non_finite(float p_x) {
	uint32_t bits;
	std::memcpy(&bits, &p_x, sizeof(bits));
	return (bits & 0x7f800000u) == 0x7f800000u;
}

// Replaces every NaN/inf in the buffer with silence and returns how many there
// were. The clean case is one branch-free pass. Used on the master bus output.
inline int silence_non_finite(float *p_buffer, int p_frames) {
	uint32_t any = 0;
	for (int i = 0; i < p_frames; i++) {
		any |= (uint32_t)is_non_finite(p_buffer[i]);
	}
	if (!any) {
		return 0;
	}
	int count = 0;
	for (int i = 0; i < p_frames; i++) {
		if (is_non_finite(p_buffer[i])) {
			p_buffer[i] = 0.0f;
			count++;
		}
	}
	return count;
}

// The sample's bits without the sign. Integer comparisons of these order the
// magnitudes, with inf and then NaN above every finite value.
inline uint32_t magnitude_bits(float p_x) {
	uint32_t bits;
	std::memcpy(&bits, &p_x, sizeof(bits));
	return bits & 0x7fffffffu;
}

// For one voice's block: silences the bad samples (NaN, inf, or louder than
// RUNAWAY_LIMIT) and returns how many there were. A finite sample over the
// limit means the signal ran away: the climb up to it is noise as well, so the
// whole buffer is silenced and r_runaway is set. r_peak is the largest magnitude
// of a clean buffer. The clean case is one branch-free pass.
inline int silence_bad(float *p_buffer, int p_frames, bool &r_runaway, float &r_peak) {
	const uint32_t limit = magnitude_bits(RUNAWAY_LIMIT);
	uint32_t largest = 0;
	for (int i = 0; i < p_frames; i++) {
		const uint32_t magnitude = magnitude_bits(p_buffer[i]);
		largest = magnitude > largest ? magnitude : largest;
	}
	r_runaway = false;
	r_peak = 0.0f;
	if (largest <= limit) {
		std::memcpy(&r_peak, &largest, sizeof(r_peak));
		return 0;
	}
	int count = 0;
	for (int i = 0; i < p_frames; i++) {
		const uint32_t magnitude = magnitude_bits(p_buffer[i]);
		if (magnitude > limit) {
			r_runaway = r_runaway || !is_non_finite(p_buffer[i]);
			p_buffer[i] = 0.0f;
			count++;
		}
	}
	if (r_runaway) {
		std::memset(p_buffer, 0, sizeof(float) * p_frames);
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
