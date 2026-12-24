#include "synth_meter.h"
#include "output_stage.h"
#include <cmath>

namespace godot {

void SynthBandSplit::set_rate(float p_sample_rate) {
	const auto coefficient = [p_sample_rate](double p_hz) {
		const double g = std::tan(3.14159265358979323846 * std::fmin(p_hz / p_sample_rate, 0.45));
		return (float)(g / (1.0 + g));
	};
	g_low = coefficient(LOW_HZ);
	g_high = coefficient(HIGH_HZ);
}

void SynthBandSplit::reset() {
	for (float &s : state) {
		s = 0.0f;
	}
}

void SynthMeter::set_enabled(bool p_enabled) {
	if (p_enabled == enabled.load(std::memory_order_relaxed)) {
		return;
	}
	epoch.fetch_add(1, std::memory_order_relaxed);
	enabled.store(p_enabled, std::memory_order_release);
}

void SynthMeter::set_release_ms(float p_ms) {
	// Written so that NaN lands on 0.
	release_ms.store(p_ms > 0.0f ? std::fmin(p_ms, 60000.0f) : 0.0f, std::memory_order_relaxed);
}

float SynthMeter::get(Value p_value) const {
	if (!enabled.load(std::memory_order_relaxed) || published_epoch.load(std::memory_order_acquire) != epoch.load(std::memory_order_relaxed)) {
		return 0.0f;
	}
	return published[p_value].load(std::memory_order_relaxed);
}

void SynthMeter::clear_window() {
	sum_left = 0.0;
	sum_right = 0.0;
	for (double &sum : sum_band) {
		sum = 0.0;
	}
	peak = 0.0f;
	count = 0;
}

void SynthMeter::feed(const AudioFrame *p_frames, int p_count, int64_t p_position, float p_sample_rate) {
	const uint32_t now = epoch.load(std::memory_order_relaxed);
	if (now != seen_epoch || p_position != next_position || p_sample_rate != rate) {
		seen_epoch = now;
		rate = p_sample_rate;
		bands.set_rate(rate);
		bands.reset();
		clear_window();
		for (float &value : held) {
			value = 0.0f;
		}
	}
	next_position = p_position + p_count;

	for (int i = 0; i < p_count; i++) {
		// A NaN or inf would stay in the filters for good.
		const float left = OutputStage::is_non_finite(p_frames[i].left) ? 0.0f : p_frames[i].left;
		const float right = OutputStage::is_non_finite(p_frames[i].right) ? 0.0f : p_frames[i].right;
		sum_left += (double)left * left;
		sum_right += (double)right * right;
		peak = std::fmax(peak, std::fmax(std::fabs(left), std::fabs(right)));
		float low = 0.0f;
		float mid = 0.0f;
		float high = 0.0f;
		bands.tick(0.5f * (left + right), low, mid, high);
		sum_band[0] += (double)low * low;
		sum_band[1] += (double)mid * mid;
		sum_band[2] += (double)high * high;
		count++;
		if ((p_position + i + 1) % WINDOW == 0) {
			close_window();
		}
	}
}

void SynthMeter::close_window() {
	float values[VALUE_COUNT];
	const double scale = 1.0 / (double)count;
	values[LEVEL] = (float)std::sqrt(std::fmax(sum_left, sum_right) * scale);
	values[PEAK] = peak;
	for (int band = 0; band < 3; band++) {
		values[LOW + band] = (float)std::sqrt(sum_band[band] * scale);
	}
	const float ms = release_ms.load(std::memory_order_relaxed);
	const float keep = ms > 0.0f ? (float)std::exp(-WINDOW / (0.001 * ms * rate)) : 0.0f;
	for (int i = 0; i < VALUE_COUNT; i++) {
		held[i] = std::fmax(values[i], held[i] * keep);
		if (held[i] < 1.0e-6f) {
			held[i] = 0.0f; // -120 dB: silence reads as exactly 0
		}
		published[i].store(held[i], std::memory_order_relaxed);
	}
	published_epoch.store(seen_epoch, std::memory_order_release);
	clear_window();
}

} // namespace godot
