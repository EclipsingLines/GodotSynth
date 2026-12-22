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
	float lp1 = 0.0f;
	float lp2 = 0.0f;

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
		samples = samples > longest ? longest : samples;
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
		const float window = 0.5f - 0.5f * std::cos(6.2831853f * ((float)position + 0.5f) / (float)burst);
		state ^= state << 13;
		state ^= state >> 17;
		state ^= state << 5;
		const float white = (float)(state >> 8) * (2.0f / 16777216.0f) - 1.0f;
		position++;
		// Modal mode windows the noise too; a string's period is filled flat.
		const float noisy = unit_area ? white * window * noise_scale : white;
		return level * ((1.0f - noise) * window * pulse_scale + noise * noisy);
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
