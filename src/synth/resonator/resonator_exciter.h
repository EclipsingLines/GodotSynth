#ifndef RESONATOR_EXCITER_H
#define RESONATOR_EXCITER_H

#include <cmath>
#include <cstdint>
#include <cstring>

namespace godot {

// The pick or mallet: a short burst, a smooth pulse mixed with noise, behind two
// one-pole low-passes. A harder hit (velocity) is louder, shorter and brighter.
// The noise is seeded from the note, so a note always sounds the same.
class ResonatorExciter {
private:
	uint32_t state = 1;
	int position = 0;
	int burst = 0;
	int length = 0;
	float noise = 0.0f;
	float pulse_scale = 0.0f;
	float noise_scale = 0.0f;
	float level = 0.0f;
	float alpha = 1.0f;
	bool unit_area = false;
	// What is taken out of the noise in modal mode: offset + even * cos + odd * sin
	// of the note's frequency, around the middle of the burst.
	float noise_offset = 0.0f;
	float noise_even = 0.0f;
	float noise_odd = 0.0f;
	double omega = 0.0;
	float lp1 = 0.0f;
	float lp2 = 0.0f;

	float window_at(int p_position) const {
		return 0.5f - 0.5f * std::cos(6.2831853f * ((float)p_position + 0.5f) / (float)burst);
	}

	double phase_at(int p_position) const {
		return omega * ((double)p_position - 0.5 * (double)(burst - 1));
	}

	// A burst this short drives the fundamental with its (nearly) plain sum.
	// Random noise can cancel the pulse there, and some notes nearly vanish. So
	// the noise's mean and its part at the fundamental are fitted (by window
	// weighted least squares; the odd part is separate by symmetry) and later
	// subtracted: the pulse alone sets the level of the note.
	void separate_noise() {
		double weights = 0.0;
		double cosines = 0.0;
		for (int i = 0; i < burst; i++) {
			const double window = window_at(i);
			weights += window;
			cosines += window * std::cos(phase_at(i));
		}
		const double cos_mean = cosines / weights;
		uint32_t preview = state;
		double total = 0.0;
		double even = 0.0;
		double even_norm = 0.0;
		double odd = 0.0;
		double odd_norm = 0.0;
		for (int i = 0; i < burst; i++) {
			const double window = window_at(i);
			const double white = white_noise(preview);
			const double c = std::cos(phase_at(i)) - cos_mean;
			const double s = std::sin(phase_at(i));
			total += window * white;
			even += window * white * c;
			even_norm += window * c * c;
			odd += window * white * s;
			odd_norm += window * s * s;
		}
		noise_even = even_norm > 1.0e-12 * weights ? (float)(even / even_norm) : 0.0f;
		noise_odd = odd_norm > 1.0e-12 * weights ? (float)(odd / odd_norm) : 0.0f;
		noise_offset = (float)(total / weights - (double)noise_even * cos_mean);
	}

	static float white_noise(uint32_t &p_state) {
		p_state ^= p_state << 13;
		p_state ^= p_state >> 17;
		p_state ^= p_state << 5;
		return (float)(p_state >> 8) * (2.0f / 16777216.0f) - 1.0f;
	}

public:
	// The burst never lasts longer than one period of the note (half a period
	// in modal mode), which keeps its energy at the fundamental. p_unit_area scales the burst so that its
	// spectrum is about 1 at low frequencies (modal mode); otherwise it peaks at
	// about 1 (string mode, which normalises the filled period afterwards).
	void start(float p_note, float p_sample_rate, float p_frequency, float p_velocity, float p_brightness, float p_noise, bool p_unit_area) {
		uint32_t bits = 0;
		std::memcpy(&bits, &p_note, sizeof(bits));
		state = (bits * 2654435761u) ^ 0x9E3779B9u;
		if (state == 0) {
			state = 1;
		}

		const float hardness = p_brightness * (0.3f + 0.7f * p_velocity);
		const float seconds = 0.003f - 0.0026f * hardness;
		const float period = p_sample_rate / p_frequency;
		float samples = seconds * p_sample_rate;
		const float longest = p_unit_area ? 0.5f * period : period;
		if (p_unit_area) {
			// Where the longest hit (3 ms) does not fit, all are shortened by the
			// same factor, so a harder hit is still the shorter one.
			const float fit = longest / (0.003f * p_sample_rate);
			samples *= fit < 1.0f ? fit : 1.0f;
		} else {
			samples = samples > longest ? longest : samples;
		}
		burst = samples < 2.0f ? 2 : (int)samples;

		float cutoff = p_frequency + 200.0f * std::pow(2.0f, 6.6f * hardness);
		cutoff = cutoff > 0.45f * p_sample_rate ? 0.45f * p_sample_rate : cutoff;
		alpha = 1.0f - std::exp(-6.2831853f * cutoff / p_sample_rate);
		// Run on until the low-passes have emptied.
		length = burst + 2 + (int)(12.0f / alpha);

		noise = p_noise;
		// A Hann window of N samples sums to N / 2, its square to 3 N / 8.
		pulse_scale = p_unit_area ? 2.0f / (float)burst : 1.0f;
		noise_scale = p_unit_area ? 1.0f / std::sqrt(0.375f * (float)burst) : 1.0f;
		level = p_velocity;
		unit_area = p_unit_area;
		position = 0;
		lp1 = 0.0f;
		lp2 = 0.0f;

		noise_offset = 0.0f;
		noise_even = 0.0f;
		noise_odd = 0.0f;
		omega = 6.283185307179586 * (double)p_frequency / (double)p_sample_rate;
		if (unit_area && noise > 0.0f) {
			separate_noise();
		}
	}

	bool is_done() const { return position >= length; }
	int get_burst_length() const { return burst; }
	float get_coefficient() const { return alpha; }

	// Next sample of the unfiltered burst, zero after its end.
	float next_raw() {
		if (position >= burst) {
			position++;
			return 0.0f;
		}
		const float window = window_at(position);
		const float white = white_noise(state);
		position++;
		// Modal mode windows the noise too; a string's period is filled flat.
		float noisy = white;
		if (unit_area) {
			const double phase = phase_at(position - 1);
			const float fitted = noise_offset + noise_even * (float)std::cos(phase) + noise_odd * (float)std::sin(phase);
			noisy = (white - fitted) * window * noise_scale;
		}
		const float pulse = unit_area ? 1.0f - 0.5f * noise : 1.0f - noise;
		return level * (pulse * window * pulse_scale + noise * noisy);
	}

	// Next sample of the filtered burst.
	float next() {
		lp1 += alpha * (next_raw() - lp1);
		lp2 += alpha * (lp1 - lp2);
		return lp2;
	}
};

} // namespace godot

#endif // RESONATOR_EXCITER_H
