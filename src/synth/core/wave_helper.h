#pragma once
#ifndef WAVE_HELPER_H
#define WAVE_HELPER_H

#include <cmath>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {

class WaveHelper {
public:
	enum WaveType {
		SINE = 0,
		SQUARE,
		TRIANGLE,
		SAW,
		LOG_SAW,
		EXP_SAW,
		PULSE,
		NOISE,
		SUPER_SAW,
		SUB_SQUARE,
		PULSE_TRAIN,
		SINE_FOLD,
		ADDITIVE,
		SYNC_SAW,
		// Noise made by the virtual analog voice itself. New types go here, at
		// the end: saved files hold the numbers.
		PINK_NOISE,
		BROWN_NOISE,
		PITCHED_NOISE,
		WAVE_TYPE_MAX
	};

#define WAVE_ENUM_VALUES "Sine,Square,Triangle,Saw,Log Saw,Exp Saw,Pulse,Noise,Super Saw,Sub Square,Pulse Train,Sine Fold,Additive,Sync Saw,Pink Noise,Brown Noise,Pitched Noise"

	// Math::fposmod(phase, 1.0f), without the call into libm for a phase that
	// is already in range. Adding 0 turns -0 into 0, as fposmod does.
	static float wrap_phase(float phase) {
		return phase >= 0.0f && phase < 1.0f ? phase + 0.0f : Math::fposmod(phase, 1.0f);
	}

	static float get_wave_sample(float phase, WaveType wave_type, float pulse_width = 0.5f, bool unipolar = false) {
		phase = wrap_phase(phase); // Ensure phase is 0-1
		pulse_width = Math::clamp(pulse_width, 0.01f, 0.99f); // Keep pulse width in valid range

		switch (wave_type) {
			case SINE: {
				// Apply pulse width by stretching/compressing the sine wave
				float adjusted_phase = phase < pulse_width ? (phase / pulse_width) * 0.5f : 0.5f + ((phase - pulse_width) / (1.0f - pulse_width)) * 0.5f;
				return unipolar ? 0.5f * (1.0f + std::sin(2.0f * Math::PI * adjusted_phase))
								: std::sin(2.0f * Math::PI * adjusted_phase);
			}

			case SQUARE:
				return (phase < pulse_width) ? (unipolar ? 1.0f : 1.0f)
											 : (unipolar ? 0.0f : -1.0f);

			case TRIANGLE: {
				// Adjust triangle wave based on pulse width
				float tri_phase = phase < pulse_width ? (phase / pulse_width) * 0.5f : 0.5f + ((phase - pulse_width) / (1.0f - pulse_width)) * 0.5f;
				return unipolar ? Math::abs(2.0f * tri_phase - 1.0f)
								: 4.0f * Math::abs(tri_phase - 0.5f) - 1.0f;
			}

			case SAW: {
				// Adjust saw wave based on pulse width
				float saw_phase = phase < pulse_width ? (phase / pulse_width) * 0.5f : 0.5f + ((phase - pulse_width) / (1.0f - pulse_width)) * 0.5f;
				return unipolar ? saw_phase : 2.0f * saw_phase - 1.0f;
			}

			case LOG_SAW: {
				// Adjust logarithmic saw based on pulse width
				float log_phase = phase < pulse_width ? (phase / pulse_width) * 0.5f : 0.5f + ((phase - pulse_width) / (1.0f - pulse_width)) * 0.5f;
				return unipolar ? std::log(1.0f + 9.0f * log_phase) / std::log(10.0f)
								: 2.0f * (std::log(1.0f + 9.0f * log_phase) / std::log(10.0f)) - 1.0f;
			}

			case EXP_SAW: {
				// Adjust exponential saw based on pulse width
				float exp_phase = phase < pulse_width ? (phase / pulse_width) * 0.5f : 0.5f + ((phase - pulse_width) / (1.0f - pulse_width)) * 0.5f;
				return unipolar ? std::exp(exp_phase) / std::exp(1.0f)
								: 2.0f * (std::exp(exp_phase) / std::exp(1.0f)) - 1.0f;
			}

			case PULSE:
				return (phase < pulse_width) ? (unipolar ? 1.0f : 1.0f)
											 : (unipolar ? 0.0f : -1.0f);

			case NOISE:
				return unipolar ? (float)rand() / RAND_MAX
								: 2.0f * ((float)rand() / RAND_MAX) - 1.0f;

			case SUPER_SAW: {
				// Super saw - multiple detuned saw waves
				// pulse_width controls how many saws (1-7)
				int num_saws = 1 + static_cast<int>(6.0f * pulse_width); // 1 to 7 saws
				float detune_amount = 0.01f; // Amount of detuning between saws
				float result = 0.0f;

				for (int i = 0; i < num_saws; i++) {
					// Calculate detune factor, centered around original phase
					float detune = (i - (num_saws - 1) / 2.0f) * detune_amount;
					float detuned_phase = Math::fposmod(phase + detune, 1.0f);

					// Get basic saw wave
					float saw_phase = detuned_phase;
					float saw_value = unipolar ? saw_phase : 2.0f * saw_phase - 1.0f;

					// Add to result with slight amplitude reduction for more saws
					result += saw_value / std::sqrt(static_cast<float>(num_saws));
				}

				return result;
			}

			case SUB_SQUARE: {
				// Sub square: a square an octave below the note. A stateless
				// phase can't run at half rate (phase * 0.5 only covers the first
				// half of the sub cycle, which is a DC offset), so the caller
				// passes the sub-oscillator's own phase here. The VA engine keeps
				// a separate half-rate accumulator for it.
				return (phase < pulse_width) ? 1.0f
											 : (unipolar ? 0.0f : -1.0f);
			}

			case PULSE_TRAIN: {
				// Pulse train - series of narrow pulses at regular intervals
				// pulse_width controls pulse density (0.01 = sparse, 0.99 = dense)
				float pulse_period = 1.0f / (1.0f + 9.0f * pulse_width); // Maps 0.01-0.99 to 0.1-0.01 period
				float pulse_duration = pulse_period * 0.2f; // Each pulse is 20% of the period
				float local_phase = Math::fposmod(phase, pulse_period);
				return (local_phase < pulse_duration) ? (unipolar ? 1.0f : 1.0f)
													  : (unipolar ? 0.0f : -1.0f);
			}

			case SINE_FOLD: {
				// Sine fold - sine wave that folds back when exceeding threshold
				// pulse_width controls folding threshold (lower = more folding)
				float threshold = 0.1f + 0.8f * pulse_width; // Maps 0.01-0.99 to 0.108-0.892
				float sine_val = std::sin(2.0f * Math::PI * phase);

				// Apply folding
				while (std::abs(sine_val) > threshold) {
					if (sine_val > threshold) {
						sine_val = 2.0f * threshold - sine_val;
					} else if (sine_val < -threshold) {
						sine_val = -2.0f * threshold - sine_val;
					}
				}

				// Normalize to full range
				sine_val = sine_val / threshold;

				return unipolar ? 0.5f * (sine_val + 1.0f) : sine_val;
			}

			case ADDITIVE: {
				// Additive harmonic - fundamental plus harmonics
				// pulse_width controls harmonic content (more width = more harmonics)
				int num_harmonics = 1 + static_cast<int>(15.0f * pulse_width); // 1-16 harmonics
				float result = 0.0f;
				float amp_sum = 0.0f;

				for (int i = 1; i <= num_harmonics; i++) {
					// Amplitude decreases for higher harmonics
					float harmonic_amp = 1.0f / i;
					result += harmonic_amp * std::sin(2.0f * Math::PI * phase * i);
					amp_sum += harmonic_amp;
				}

				// Normalize
				result /= amp_sum;

				return unipolar ? 0.5f * (result + 1.0f) : result;
			}

			case SYNC_SAW: {
				// Sync saw - hard-sync sawtooth oscillator
				// pulse_width controls the sync ratio (1.0 to 10.0)
				float sync_ratio = 1.0f + 9.0f * pulse_width; // Maps 0.01-0.99 to 1.09-9.91
				float master_phase = phase;
				float slave_phase = Math::fposmod(phase * sync_ratio, 1.0f);

				// Reset slave oscillator when master completes a cycle
				if (master_phase < 0.01f) {
					slave_phase = 0.0f;
				}

				// Generate sawtooth wave from slave oscillator
				float saw_value = unipolar ? slave_phase : 2.0f * slave_phase - 1.0f;

				return saw_value;
			}

			default:
				// Out of line and not a case of the switch: the loop of a plain
				// note measured slower with more code here.
				return is_voice_noise(wave_type) ? get_stepped_noise(phase, unipolar) : 0.0f;
		}
	}

	// Coloured and pitched noise need the state of a voice (see
	// VAOscillatorEngine). Without one, as in an LFO, each cycle holds the same
	// 16 random steps.
	static _NO_INLINE_ float get_stepped_noise(float phase, bool unipolar) {
		uint32_t x = static_cast<uint32_t>(phase * 16.0f) * 0x9e3779b9u + 0x85ebca6bu;
		x = (x ^ (x >> 16)) * 0x85ebca6bu;
		x = (x ^ (x >> 13)) * 0xc2b2ae35u;
		x ^= x >> 16;
		const float value = static_cast<float>(x >> 8) * (2.0f / 16777216.0f) - 1.0f;
		return unipolar ? 0.5f * (value + 1.0f) : value;
	}

	static bool is_voice_noise(WaveType wave_type) {
		return wave_type == PINK_NOISE || wave_type == BROWN_NOISE || wave_type == PITCHED_NOISE;
	}

	// The mean over one cycle (the DC part) of the shapes above; 0 for noise and
	// the super saw, which unison does not copy.
	static float get_wave_mean(WaveType wave_type, float pulse_width) {
		pulse_width = Math::clamp(pulse_width, 0.01f, 0.99f);
		// The warped shapes spend pulse_width of the cycle on their first half.
		const auto warped = [pulse_width](float p_first, float p_second) {
			return pulse_width * p_first + (1.0f - pulse_width) * p_second;
		};
		switch (wave_type) {
			case SINE:
				return (float)(2.0 / Math::PI) * warped(1.0f, -1.0f);
			case SQUARE:
			case PULSE:
			case SUB_SQUARE:
				return 2.0f * pulse_width - 1.0f;
			case SAW:
				return warped(-0.5f, 0.5f);
			case LOG_SAW: {
				// The integral of log10(1 + 9x).
				const auto integral = [](float x) { return ((1.0f + 9.0f * x) * std::log(1.0f + 9.0f * x) - 9.0f * x) / (9.0f * std::log(10.0f)); };
				const float half = integral(0.5f);
				return warped(4.0f * half - 1.0f, 4.0f * (integral(1.0f) - half) - 1.0f);
			}
			case EXP_SAW: {
				const float e = std::exp(1.0f);
				const float half = std::exp(0.5f);
				return warped(4.0f * (half - 1.0f) / e - 1.0f, 4.0f * (e - half) / e - 1.0f);
			}
			case PULSE_TRAIN: {
				const float period = 1.0f / (1.0f + 9.0f * pulse_width);
				const float whole = std::floor(1.0f / period);
				const float high = whole * period * 0.2f + Math::min(period * 0.2f, 1.0f - whole * period);
				return 2.0f * high - 1.0f;
			}
			case SYNC_SAW: {
				const float ratio = 1.0f + 9.0f * pulse_width;
				const float rest = ratio - std::floor(ratio);
				return (std::floor(ratio) + rest * rest) / ratio - 1.0f;
			}
			default:
				return 0.0f;
		}
	}

	// Super saw with real detune: each saw runs its own phase accumulator at
	// get_super_saw_ratio(i) times the note frequency. pulse_width picks how
	// many saws sound (1-7), as in the stateless version above.
	static const int SUPER_SAW_VOICES = 7;

	static int get_super_saw_count(float pulse_width) {
		pulse_width = Math::clamp(pulse_width, 0.01f, 0.99f);
		return 1 + static_cast<int>(6.0f * pulse_width);
	}

	// Frequency ratio of saw i: centre saw first, then pairs spreading out by
	// 8 cents per step (0, -8, +8, -16, +16, -24, +24 cents).
	static float get_super_saw_ratio(int i) {
		static const float ratios[SUPER_SAW_VOICES] = {
			1.0f,
			0.99538968f, // -8 cents
			1.00463167f, // +8 cents
			0.99080061f, // -16 cents
			1.00928480f, // +16 cents
			0.98623270f, // -24 cents
			1.01395948f, // +24 cents
		};
		return ratios[i];
	}

	// Fixed, spread start phases so the saws don't start perfectly aligned.
	static float get_super_saw_start_phase(int i) {
		static const float phases[SUPER_SAW_VOICES] = { 0.0f, 0.618f, 0.236f, 0.854f, 0.472f, 0.090f, 0.708f };
		return phases[i];
	}

	static float get_super_saw_sample(const float *phases, float pulse_width, bool unipolar = false) {
		int num_saws = get_super_saw_count(pulse_width);
		float result = 0.0f;
		for (int i = 0; i < num_saws; i++) {
			result += unipolar ? phases[i] : 2.0f * phases[i] - 1.0f;
		}
		return result / std::sqrt(static_cast<float>(num_saws));
	}

	// --- Band-limited (PolyBLEP) versions -----------------------------------
	//
	// A naive saw or square jumps from one sample to the next, and every
	// harmonic above Nyquist folds back as an inharmonic alias. PolyBLEP
	// replaces the two samples around each jump with a polynomial step, which
	// removes most of that aliasing at almost no cost. `dt` is the phase
	// increment per sample (frequency / sample rate).

	// Correction for a unit-height (-1 to +1) step at phase 0. Add it for a
	// rising step, subtract it for a falling one.
	static inline float poly_blep(float t, float dt) {
		if (dt <= 0.0f) {
			return 0.0f;
		}
		if (t < dt) {
			t /= dt;
			return t + t - t * t - 1.0f;
		}
		if (t > 1.0f - dt) {
			t = (t - 1.0f) / dt;
			return t * t + t + t + 1.0f;
		}
		return 0.0f;
	}

	// Bipolar sample with PolyBLEP on the waveforms that have hard steps (saw,
	// square, pulse, sub square). Every other waveform is the plain
	// get_wave_sample(). For SUB_SQUARE, pass the sub-oscillator's own phase
	// and its own (half) increment.
	static float get_wave_sample_bl(float phase, WaveType wave_type, float pulse_width, float dt) {
		switch (wave_type) {
			case SAW: {
				// The pulse-width warp only bends the ramp; the only step is
				// the 1 -> -1 drop at the end of the cycle.
				float value = get_wave_sample(phase, SAW, pulse_width);
				phase = wrap_phase(phase);
				return value - poly_blep(phase, dt);
			}
			case SQUARE:
			case PULSE:
			case SUB_SQUARE: {
				phase = wrap_phase(phase);
				pulse_width = Math::clamp(pulse_width, 0.01f, 0.99f);
				float value = (phase < pulse_width) ? 1.0f : -1.0f;
				value += poly_blep(phase, dt); // Rising step at 0
				value -= poly_blep(wrap_phase(phase - pulse_width), dt); // Falling step at pulse_width
				return value;
			}
			default:
				return get_wave_sample(phase, wave_type, pulse_width);
		}
	}

	static float get_super_saw_sample_bl(const float *phases, float pulse_width, float dt) {
		int num_saws = get_super_saw_count(pulse_width);
		float result = 0.0f;
		for (int i = 0; i < num_saws; i++) {
			result += 2.0f * phases[i] - 1.0f - poly_blep(phases[i], dt * get_super_saw_ratio(i));
		}
		return result / std::sqrt(static_cast<float>(num_saws));
	}
};

} // namespace godot

#endif // WAVE_HELPER_H
VARIANT_ENUM_CAST(godot::WaveHelper::WaveType);
