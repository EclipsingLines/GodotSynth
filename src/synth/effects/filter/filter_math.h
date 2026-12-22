#ifndef FILTER_MATH_H
#define FILTER_MATH_H

#include <cmath>
#include <godot_cpp/core/math.hpp>

namespace godot {
namespace filter_math {

// Far above any real signal (the output stage mutes a voice at 1e8) and far
// enough under FLT_MAX that nothing inside a filter overflows. NaN passes, so
// that the output stage still sees it.
inline float limit_input(float x) {
	return x > 1.0e18f ? 1.0e18f : (x < -1.0e18f ? -1.0e18f : x);
}

// g = tan(PI * fc / fs), the integrator gain of a trapezoidal filter. The
// prewarping puts the cutoff at fc in Hz; fc stays in 20 Hz .. 20 kHz and
// under 0.49 of the sample rate (3920 Hz at 8 kHz).
inline float prewarp(float cutoff, float sample_rate) {
	const float highest = MIN(20000.0f, 0.49f * sample_rate);
	return std::tan(static_cast<float>(Math::PI) * Math::clamp(cutoff, 20.0f, highest) / sample_rate);
}

// Trapezoidal (topology preserving) state variable filter. The state is that of
// the two integrators, so it stays meaningful while the coefficients change, and
// the filter is stable for every g > 0 and damping k > 0 (k = 1 / Q).
// Low-pass: v2. Band-pass (peak gain Q): v1. High-pass: x - k v1 - v2.
struct Svf {
	float s1 = 0.0f;
	float s2 = 0.0f;
	float a1 = 1.0f;
	float a2 = 0.0f;
	float a3 = 0.0f;

	void set(float g, float k) {
		a1 = 1.0f / (1.0f + g * (g + k));
		a2 = g * a1;
		a3 = g * a2;
	}

	void tick(float x, float &v1, float &v2) {
		const float v3 = x - s2;
		v1 = a1 * s1 + a2 * v3;
		v2 = s2 + a2 * s1 + a3 * v3;
		s1 = 2.0f * v1 - s1;
		s2 = 2.0f * v2 - s2;
	}

	void reset() {
		s1 = s2 = 0.0f;
	}
};

// Takes N coefficients to new values so that a parameter that jumps makes no step
// in the output: a change of more than 3 % is followed over about half a
// millisecond. Smaller steps (envelopes, sweeps) and the first target after
// reset() are taken at once.
template <int N>
struct Glide {
	float value[N] = {};
	float target[N] = {};
	float step = 1.0f;
	float rate = 0.0f;
	bool moving = false;
	bool primed = false;

	// Call after changing `target`.
	void start(float sample_rate) {
		if (sample_rate != rate) {
			rate = sample_rate;
			step = 1.0f - std::exp(-1.0f / (0.0005f * sample_rate));
		}
		bool jump = false;
		for (int i = 0; i < N; i++) {
			jump = jump || std::fabs(target[i] - value[i]) > 0.03f * std::fabs(value[i]) + 1.0e-3f;
		}
		// A glide under way runs on to the new target.
		if (!primed || (!moving && !jump)) {
			primed = true;
			for (int i = 0; i < N; i++) {
				value[i] = target[i];
			}
		}
		moving = true;
	}

	// Once per sample; true if `value` changed. A NaN target is taken at once, and
	// so is the next one after it.
	bool advance() {
		if (!moving) {
			return false;
		}
		moving = false;
		for (int i = 0; i < N; i++) {
			value[i] += step * (target[i] - value[i]);
			moving = moving || std::fabs(target[i] - value[i]) > 1.0e-5f * std::fabs(target[i]) + 1.0e-7f;
		}
		if (!moving) {
			for (int i = 0; i < N; i++) {
				value[i] = target[i];
			}
		}
		return true;
	}

	void reset() {
		moving = false;
		primed = false;
	}
};

// tanh(x) / x from the rational approximation x (27 + x^2) / (27 + 9 x^2), held
// at tanh = 1 from |x| = 3 on. Off tanh(x) by at most 0.024.
inline float tanh_gain(float x) {
	const float a = std::fabs(x);
	if (a >= 3.0f) {
		return 1.0f / a;
	}
	return (27.0f + x * x) / (27.0f + 9.0f * x * x);
}

} // namespace filter_math
} // namespace godot

#endif // FILTER_MATH_H
