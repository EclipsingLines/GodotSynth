#ifndef SYNTH_METER_H
#define SYNTH_METER_H

#include <atomic>
#include <cstdint>
#include <godot_cpp/classes/audio_frame.hpp>

namespace godot {

// Splits a signal into three bands, at about 200 Hz and 2.5 kHz, with two
// one-pole filters in series per edge.
struct SynthBandSplit {
	static constexpr double LOW_HZ = 200.0;
	static constexpr double HIGH_HZ = 2500.0;

	float g_low = 0.0f;
	float g_high = 0.0f;
	float state[8] = {};

	void set_rate(float p_sample_rate);
	void reset();
	void tick(float p_in, float &r_low, float &r_mid, float &r_high) {
		r_low = lowpass(lowpass(p_in, g_low, state[0]), g_low, state[1]);
		const float above = highpass(highpass(p_in, g_low, state[2]), g_low, state[3]);
		r_mid = lowpass(lowpass(above, g_high, state[4]), g_high, state[5]);
		r_high = highpass(highpass(p_in, g_high, state[6]), g_high, state[7]);
	}

private:
	static float lowpass(float p_in, float p_g, float &r_state) {
		const float v = (p_in - r_state) * p_g;
		const float out = v + r_state;
		r_state = out + v;
		return out;
	}
	static float highpass(float p_in, float p_g, float &r_state) { return p_in - lowpass(p_in, p_g, r_state); }
};

/**
 * @brief The level of a playback's output, for the game to read.
 *
 * Plain C++, owned by SynthAudioStreamPlayback. It measures windows of WINDOW
 * frames on a fixed grid of the playback's clock, so the result does not depend
 * on how the mix is cut into blocks. Each published value rises at once and
 * falls with the release time, on the audio clock: how often it is read makes no
 * difference. Each value is an atomic of its own.
 */
class SynthMeter {
public:
	enum Value {
		LEVEL, ///< RMS of the louder channel
		PEAK,
		LOW, ///< RMS of the bands of the mono sum
		MID,
		HIGH,
		VALUE_COUNT,
	};
	static const int WINDOW = 512;
	static constexpr float DEFAULT_RELEASE_MS = 150.0f;

	// Main thread.
	void set_enabled(bool p_enabled);
	void set_release_ms(float p_ms);
	// Any thread.
	bool is_enabled() const { return enabled.load(std::memory_order_relaxed); }
	// 0 while off, and until a window has been measured since it was switched on.
	float get(Value p_value) const;

	// Audio thread: the frames from p_position on. Only reads them.
	void feed(const AudioFrame *p_frames, int p_count, int64_t p_position, float p_sample_rate);

private:
	std::atomic<bool> enabled{ false };
	std::atomic<uint32_t> epoch{ 0 }; // Counts set_enabled(): old values are stale
	std::atomic<uint32_t> published_epoch{ 0 };
	std::atomic<float> release_ms{ DEFAULT_RELEASE_MS };
	std::atomic<float> published[VALUE_COUNT] = {};

	// Audio thread
	SynthBandSplit bands;
	float rate = 0.0f;
	uint32_t seen_epoch = 0;
	int64_t next_position = -1;
	float held[VALUE_COUNT] = {};
	double sum_left = 0.0;
	double sum_right = 0.0;
	double sum_band[3] = {};
	float peak = 0.0f;
	int count = 0;

	void clear_window();
	void close_window();
};

} // namespace godot

#endif // SYNTH_METER_H
