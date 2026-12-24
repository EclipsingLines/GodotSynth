#ifndef SYNTH_LOAD_METER_H
#define SYNTH_LOAD_METER_H

#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>

namespace godot {

// How much of its time a playback's rendering takes: the time spent on a block
// divided by the time the block lasts, so 1 is all of the time there is. One
// writer (the thread that renders), any number of readers, and reading changes
// nothing.
class SynthLoadMeter {
public:
	// Time constant of the smoothed load, in audio time: a change is 63 %
	// there after this long, whatever the block size.
	static constexpr double SMOOTH_SECONDS = 0.3;
	// The peak is the largest block of the running window and the one before,
	// so a spike stays readable for half a second to a second of audio.
	static constexpr double WINDOW_SECONDS = 0.5;
	// Not rendered for this long (wall clock): stopped, paused or suspended,
	// and everything reads 0. Longer than any driver waits between callbacks.
	static constexpr int64_t STALE_NSEC = 500000000;

	static int64_t now_nsec() {
		return std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
	}

	// Rendering thread.
	void add(int64_t p_begin_nsec, int64_t p_end_nsec, double p_block_seconds) {
		if (!(p_block_seconds > 0.0)) {
			return;
		}
		const int64_t last = rendered_at.load(std::memory_order_relaxed);
		if (last == 0 || p_begin_nsec - last > STALE_NSEC) {
			smoothed = 0.0;
			window_peak = previous_peak = 0.0f;
			window_seconds = 0.0;
		}
		const double block_load = (double)(p_end_nsec - p_begin_nsec) * 1e-9 / p_block_seconds;
		smoothed += (1.0 - std::exp(-p_block_seconds / SMOOTH_SECONDS)) * (block_load - smoothed);
		if (window_seconds >= WINDOW_SECONDS) {
			previous_peak = window_peak;
			window_peak = 0.0f;
			window_seconds = 0.0;
		}
		window_seconds += p_block_seconds;
		window_peak = std::fmax(window_peak, (float)block_load);
		load.store((float)smoothed, std::memory_order_relaxed);
		peak.store(std::fmax(window_peak, previous_peak), std::memory_order_relaxed);
		rendered_at.store(p_end_nsec, std::memory_order_relaxed);
	}

	// Any thread. Whether a block has ever been timed.
	bool has_rendered() const { return rendered_at.load(std::memory_order_relaxed) != 0; }

	// Any thread. p_now: now_nsec().
	bool is_live(int64_t p_now) const {
		const int64_t last = rendered_at.load(std::memory_order_relaxed);
		return last != 0 && p_now - last <= STALE_NSEC;
	}
	float get_load(int64_t p_now) const { return is_live(p_now) ? load.load(std::memory_order_relaxed) : 0.0f; }
	float get_peak(int64_t p_now) const { return is_live(p_now) ? peak.load(std::memory_order_relaxed) : 0.0f; }

private:
	// Rendering thread only.
	double smoothed = 0.0;
	double window_seconds = 0.0;
	float window_peak = 0.0f;
	float previous_peak = 0.0f;

	std::atomic<float> load{ 0.0f };
	std::atomic<float> peak{ 0.0f };
	std::atomic<int64_t> rendered_at{ 0 }; // 0: never
};

} // namespace godot

#endif // SYNTH_LOAD_METER_H
