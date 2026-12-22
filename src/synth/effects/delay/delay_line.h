#ifndef DELAY_LINE_H
#define DELAY_LINE_H

#include <cmath>
#include <cstddef>
#include <utility>
#include <vector>

namespace godot {

// A circular buffer of past samples, shared by the delay based effects. Plain
// C++, not a Godot class.
//
// Delays are counted in samples back from the next push(): read(1) is the
// sample pushed last, read(max) the oldest one that can be asked for. Call the
// read functions before push() to get an ordinary feedback delay. Requests
// outside [1, max] (cubic: [2, max]), NaN included, are clamped.
//
// set_max_delay() is the only function that allocates. Call it during setup,
// never on the audio thread.
class DelayLine {
	std::vector<float> buffer = std::vector<float>(4, 0.0f);
	size_t mask = 3;
	size_t write_index = 0;
	int max_delay = 1;

public:
	// Upper bound for set_max_delay(): about 87 s at 48 kHz, 16 MB.
	static constexpr int MAX_CAPACITY = 1 << 22;

	// Samples needed to hold p_seconds at p_sample_rate.
	static int samples_for(float p_seconds, float p_sample_rate) {
		const double samples = std::ceil(static_cast<double>(p_seconds) * p_sample_rate);
		if (!(samples > 1.0)) {
			return 1;
		}
		return samples < MAX_CAPACITY ? static_cast<int>(samples) : MAX_CAPACITY;
	}

	// Declares the longest delay that will be read. The buffer is a power of
	// two with room for the interpolation points past that delay. Its contents
	// survive unless the capacity has to change.
	void set_max_delay(int p_samples) {
		max_delay = p_samples < 1 ? 1 : (p_samples > MAX_CAPACITY - 3 ? MAX_CAPACITY - 3 : p_samples);
		size_t capacity = 4;
		while (capacity < static_cast<size_t>(max_delay) + 3) {
			capacity *= 2;
		}
		if (capacity != buffer.size()) {
			std::vector<float> fresh(capacity, 0.0f);
			buffer = std::move(fresh); // Also releases memory when shrinking
			mask = capacity - 1;
			write_index = 0;
		}
	}

	int get_max_delay() const { return max_delay; }
	size_t get_capacity() const { return buffer.size(); }

	void clear() {
		for (float &value : buffer) {
			value = 0.0f;
		}
		write_index = 0;
	}

	void push(float p_sample) {
		buffer[write_index] = p_sample;
		write_index = (write_index + 1) & mask;
	}

	// Unclamped access to the sample pushed p_delay pushes ago; p_delay must
	// be in [1, get_capacity()].
	float &at(int p_delay) { return buffer[(write_index - static_cast<size_t>(p_delay)) & mask]; }
	float at(int p_delay) const { return buffer[(write_index - static_cast<size_t>(p_delay)) & mask]; }

	float read(int p_delay) const {
		const int delay = p_delay < 1 ? 1 : (p_delay > max_delay ? max_delay : p_delay);
		return at(delay);
	}

	float read_linear(float p_delay) const {
		const float delay = clamp_delay(p_delay, 1.0f);
		const int whole = static_cast<int>(delay);
		const float frac = delay - static_cast<float>(whole);
		const float near = at(whole);
		return near + (at(whole + 1) - near) * frac;
	}

	// Four point Hermite (Catmull-Rom) interpolation.
	float read_cubic(float p_delay) const {
		const float delay = clamp_delay(p_delay, 2.0f);
		const int whole = static_cast<int>(delay);
		const float frac = delay - static_cast<float>(whole);
		const float y0 = at(whole - 1);
		const float y1 = at(whole);
		const float y2 = at(whole + 1);
		const float y3 = at(whole + 2);
		const float c1 = 0.5f * (y2 - y0);
		const float c2 = y0 - 2.5f * y1 + 2.0f * y2 - 0.5f * y3;
		const float c3 = 0.5f * (y3 - y0) + 1.5f * (y1 - y2);
		return ((c3 * frac + c2) * frac + c1) * frac + y1;
	}

private:
	float clamp_delay(float p_delay, float p_min) const {
		const float max = static_cast<float>(max_delay);
		if (!(p_delay >= p_min)) {
			return p_min;
		}
		return p_delay > max ? max : p_delay;
	}
};

// Turns a delay in samples into a read position that moves smoothly.
//
// The delay effects used to truncate the delay to whole samples. To sound the
// same at a constant delay time, but not step while it is swept, the fraction
// that truncation dropped from the first delay after reset() is remembered and
// subtracted from every later one: a constant time reads exactly the same whole
// sample as before, and a changing time moves continuously (at most one sample
// away from the exact value).
class DelayReadBias {
	float bias = -1.0f;

public:
	void reset() { bias = -1.0f; }

	float apply(float p_samples) {
		if (bias < 0.0f) {
			bias = p_samples > 0.0f ? p_samples - std::floor(p_samples) : 0.0f;
		}
		return p_samples - bias;
	}
};

} // namespace godot

#endif // DELAY_LINE_H
