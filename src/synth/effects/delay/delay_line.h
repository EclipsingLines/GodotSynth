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
	// Samples pushed since clear(), up to the capacity. What lies further back
	// reads as 0, so that clear() does not have to write the buffer: the audio
	// thread clears the lines of many voices in one block.
	size_t filled = 0;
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
			filled = 0;
		}
	}

	int get_max_delay() const { return max_delay; }
	size_t get_capacity() const { return buffer.size(); }

	// Takes no time that grows with the line.
	void clear() {
		write_index = 0;
		filled = 0;
	}

	void push(float p_sample) {
		buffer[write_index] = p_sample;
		write_index = (write_index + 1) & mask;
		filled += filled <= mask ? 1 : 0;
	}

	// Unclamped access to the sample pushed p_delay pushes ago; p_delay must
	// be in [1, get_capacity()].
	float at(int p_delay) const {
		const size_t delay = static_cast<size_t>(p_delay);
		return delay <= filled ? buffer[(write_index - delay) & mask] : 0.0f;
	}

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

// The coefficient exp(-2 pi frequency / sample_rate) of a one pole low-pass,
// computed again only when the frequency or the sample rate changes. It depends
// on nothing else, so reset() and duplicate() have nothing to do for it.
class OnePoleCoefficient {
	float frequency = 0.0f;
	float sample_rate = 0.0f; // 0: nothing computed yet
	float value = 0.0f;

public:
	float get(float p_frequency, float p_sample_rate) {
		if (p_frequency != frequency || p_sample_rate != sample_rate) {
			frequency = p_frequency;
			sample_rate = p_sample_rate;
			value = std::exp(-2.0f * 3.14159265358979323846 * p_frequency / p_sample_rate);
		}
		return value;
	}
};

// Turns a delay in samples into a read position: whole samples while the delay
// time holds still, moving smoothly while it is swept.
//
// The delay effects used to truncate the delay to whole samples. To sound the
// same at a constant time, but not step while it is swept, the fraction that
// truncation would drop (the bias) is subtracted from the delay, and it only
// changes while the delay time holds still:
//
// - While the time changes the bias is kept, so the read position moves exactly
//   as the delay does, however slowly or fast.
// - When the time holds after a jump (a change of more than a sample from one
//   sample to the next: another note on a pooled voice, a knob, a stepped
//   control) the bias is taken from the new time at once. The read position has
//   just jumped, so there is no smoothness to keep.
// - When the time holds after anything smaller (the end of a sweep) the bias
//   glides to the new fraction, moving the read by 0.001 sample per sample
//   (under 2 cents), which takes at most 1000 samples.
//
// So a constant time reads the same whole sample as before, whatever was played
// before it. Letting the bias only glide would leave a new note reading between
// samples for up to 1000 samples, and a tuned comb keeps that loss of treble in
// its loop. A time that never holds still is read between samples throughout.
//
// The read position is at most one sample from the exact value. A jump is
// measured in samples of delay per sample, which is the same speed (seconds per
// second) at every sample rate; faster than that no sweep can be told from a
// jump until it holds.
class DelayReadBias {
	static constexpr float GLIDE_STEP = 0.001f;
	static constexpr float JUMP = 1.0f;

	float bias = -1.0f; // Negative: nothing read since reset()
	float last = 0.0f;
	bool jumped = false;

public:
	void reset() { bias = -1.0f; }

	float apply(float p_samples) {
		const float fraction = p_samples > 0.0f && std::isfinite(p_samples) ? p_samples - std::floor(p_samples) : 0.0f;
		if (bias < 0.0f) {
			bias = fraction;
			jumped = false;
		} else if (p_samples != last) {
			jumped = std::fabs(p_samples - last) > JUMP;
		} else if (jumped) {
			bias = fraction;
			jumped = false;
		} else if (bias != fraction) {
			const float difference = fraction - bias;
			bias = std::fabs(difference) <= GLIDE_STEP ? fraction : bias + std::copysign(GLIDE_STEP, difference);
		}
		last = p_samples;
		return p_samples - bias;
	}
};

// A delay time in beats: how long it is at a tempo, and the read that changes
// over to a new length without a click.
class SyncedDelay {
	static constexpr float FADE_SECONDS = 0.03f;

	float from = 0.0f; // Samples read now; 0: nothing read since reset()
	float to = 0.0f;
	int fade_at = 0; // Samples of the fade done; 0: none
	int fade_length = 1;

public:
	// The longest echo: a longer one is halved until it fits, which keeps it on
	// the grid. The line of a synced delay holds this much.
	static constexpr float MAX_SECONDS = 4.0f;

	static float seconds(float p_beats, double p_bpm) {
		double result = p_beats * 60.0 / p_bpm;
		while (result > MAX_SECONDS) {
			result *= 0.5;
		}
		return (float)result;
	}

	void reset() {
		from = 0.0f;
		fade_at = 0;
	}

	// p_target is the synced length in whole samples, p_offset what modulation
	// adds to it.
	float read(const DelayLine &p_line, float p_target, float p_offset, float p_sample_rate) {
		if (from <= 0.0f) {
			from = p_target;
		} else if (fade_at == 0 && p_target != from) {
			to = p_target;
			fade_length = static_cast<int>(FADE_SECONDS * p_sample_rate) + 1;
			fade_at = 1;
		}
		if (fade_at == 0) {
			return p_line.read_linear(from + p_offset);
		}
		const float gain = static_cast<float>(fade_at) / static_cast<float>(fade_length);
		const float old = p_line.read_linear(from + p_offset);
		const float result = old + (p_line.read_linear(to + p_offset) - old) * gain;
		if (++fade_at >= fade_length) {
			from = to;
			fade_at = 0;
		}
		return result;
	}
};

} // namespace godot

#endif // DELAY_LINE_H
