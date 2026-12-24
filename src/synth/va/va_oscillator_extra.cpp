// Oscillator B and the noise types with state: what VAOscillatorEngine does only
// for a voice that has either. See `Extra` in the header.
#include "va_oscillator_engine.h"
#include "../core/output_stage.h"
#include "va_synth_configuration.h"
#include <atomic>
#include <cmath>

namespace godot {

namespace {

// splitmix32's finaliser; never 0, which would stop an xorshift generator.
inline uint32_t scramble(uint32_t x) {
	x += 0x9e3779b9u;
	x = (x ^ (x >> 16)) * 0x85ebca6bu;
	x = (x ^ (x >> 13)) * 0xc2b2ae35u;
	x ^= x >> 16;
	return x != 0 ? x : 1u;
}

inline float white(uint32_t &r_state) {
	uint32_t x = r_state; // xorshift32
	x ^= x << 13;
	x ^= x >> 17;
	x ^= x << 5;
	r_state = x;
	return static_cast<float>(x >> 8) * (2.0f / 16777216.0f) - 1.0f;
}

inline bool is_any_noise(WaveHelper::WaveType p_type) {
	return p_type == WaveHelper::NOISE || WaveHelper::is_voice_noise(p_type);
}

// The level of pink and brown noise, as RMS; white noise has 0.58.
constexpr float COLOUR_RMS = 0.4f;
// Steps of the pitched noise per cycle of the note.
constexpr float STEPS_PER_CYCLE = 16.0f;

} // namespace

void VAOscillatorEngine::refresh_extra() {
	const bool wanted = osc_b || WaveHelper::is_voice_noise(bottom_waveform) || WaveHelper::is_voice_noise(middle_waveform) || WaveHelper::is_voice_noise(top_waveform);
	if (!wanted) {
		extra.reset();
		return;
	}
	if (!extra) {
		extra = std::make_unique<Extra>();
		const auto find = [this](const char *p_name) -> ModulatedParameter * {
			const Ref<ModulatedParameter> param = get_parameter(p_name);
			return param.is_valid() ? param.ptr() : nullptr;
		};
		extra->param_pitch = find(VASynthConfiguration::PARAM_OSC_B_PITCH);
		extra->param_mix = find(VASynthConfiguration::PARAM_OSC_B_MIX);
		extra->param_ring = find(VASynthConfiguration::PARAM_OSC_B_RING);
		extra->param_fm = find(VASynthConfiguration::PARAM_OSC_B_FM);
		reset_extra_phases();
		seed_extra();
	}
	extra->osc_b = osc_b;
	extra->sync = osc_b_sync;
	extra->wave = osc_b_waveform;
}

void VAOscillatorEngine::set_osc_b(bool p_enabled) {
	osc_b = p_enabled;
	refresh_extra();
}

void VAOscillatorEngine::set_osc_b_sync(bool p_sync) {
	osc_b_sync = p_sync;
	refresh_extra();
}

void VAOscillatorEngine::set_osc_b_waveform(WaveHelper::WaveType p_type) {
	osc_b_waveform = p_type;
	refresh_extra();
}

void VAOscillatorEngine::reset_extra_phases() {
	Extra &x = *extra;
	for (int i = 0; i < Extra::MAX_COPIES; i++) {
		x.phase[i] = 0.0f;
		x.pending[i] = 0.0f;
	}
	// The copies of a unison voice get theirs with the first sample.
	x.fresh_phase = true;
}

void VAOscillatorEngine::seed_extra() {
	// A note with a seed repeats; every other one gets noise of its own.
	static std::atomic<uint32_t> notes{ 0 };
	Extra &x = *extra;
	const uint32_t base = noise_state != 0 ? noise_state : scramble(notes.fetch_add(1, std::memory_order_relaxed));
	Extra::Noise *const both[2] = { &x.noise_a, &x.noise_b };
	for (int i = 0; i < 2; i++) {
		Extra::Noise &noise = *both[i];
		noise = Extra::Noise();
		noise.rng = scramble(base ^ (i == 0 ? 0x50a1u : 0xb0b5u));
		noise.held = white(noise.rng);
		noise.next = white(noise.rng);
	}
	// A leaky integrator from 20 Hz up: no drift, and its level does not depend
	// on the sample rate.
	x.brown_pole = std::exp(-(float)Math::TAU * 20.0f / sample_rate);
	x.brown_gain = std::sqrt(1.0f - x.brown_pole * x.brown_pole) * COLOUR_RMS * (float)Math::SQRT3;
}

void VAOscillatorEngine::update_extra(const Ref<SynthNoteContext> &context) {
	Extra &x = *extra;
	if (!x.osc_b) {
		x.mix = 0.0f;
		x.ring = 0.0f;
		x.depth = 0.0f;
		x.bad = false;
		return;
	}
	const float pitch = x.param_pitch ? x.param_pitch->get_value(context) : 0.0f;
	const float mix = x.param_mix ? x.param_mix->get_value(context) : VASynthConfiguration::DEFAULT_OSC_B_MIX;
	const float ring = x.param_ring ? x.param_ring->get_value(context) : 0.0f;
	const float fm = x.param_fm ? x.param_fm->get_value(context) : 0.0f;
	x.bad = OutputStage::is_non_finite(pitch) || OutputStage::is_non_finite(mix) || OutputStage::is_non_finite(ring) || OutputStage::is_non_finite(fm);
	if (x.bad) {
		return;
	}
	const float semitones = CLAMP(pitch, -VASynthConfiguration::MAX_OSC_B_PITCH, VASynthConfiguration::MAX_OSC_B_PITCH);
	if (semitones != x.pitch) {
		x.pitch = semitones;
		x.ratio = std::pow(2.0f, semitones / 12.0f);
	}
	x.mix = CLAMP(mix, 0.0f, 1.0f);
	x.ring = CLAMP(ring, 0.0f, 1.0f);
	x.depth = CLAMP(fm, 0.0f, VASynthConfiguration::MAX_OSC_B_FM) / (float)Math::TAU;
	if (unison) {
		update_shared_means();
	}
}

// The means of B and of A times B over A's cycle. A synced B is cut off in the
// middle of its own, and at a whole ratio A times B has a mean that the two
// means do not give. Integrated between the corners and steps of both waves, so
// that it follows a sweep smoothly.
void VAOscillatorEngine::update_shared_means() {
	Extra &x = *extra;
	const float pulse_width = CLAMP(cached_pulse_width, 0.01f, 0.99f);
	const float morph = cached_morph_position;
	if (OutputStage::is_non_finite(pulse_width) || OutputStage::is_non_finite(morph)) {
		return;
	}
	const float from[5] = { x.ratio, pulse_width, morph, x.ring > 0.0f ? 1.0f : 0.0f, x.mix > 0.0f ? 1.0f : 0.0f };
	bool same = true;
	for (int k = 0; k < 5; k++) {
		same = same && from[k] == x.mean_from[k];
		x.mean_from[k] = from[k];
	}
	if (same) {
		return;
	}
	x.mean_b = 0.0f;
	x.mean_ab = 0.0f;
	if (is_any_noise(x.wave) || (x.mix <= 0.0f && x.ring <= 0.0f)) {
		return;
	}
	const WaveHelper::WaveType shape = x.wave == WaveHelper::SUPER_SAW ? WaveHelper::SAW : (x.wave == WaveHelper::SUB_SQUARE ? WaveHelper::SQUARE : x.wave);
	const float ratio = x.ratio * (x.wave == WaveHelper::SUB_SQUARE ? 0.5f : 1.0f);
	const float free_b = WaveHelper::get_wave_mean(shape, pulse_width);
	const float free_ab = unison->dc * free_b;

	// A free B only keeps a relation to A at a whole (or, over two cycles of A,
	// half) ratio. Close to one, the two means are blended.
	float at_ratio = ratio;
	float weight = 1.0f;
	if (!x.sync) {
		at_ratio = std::round(ratio * 2.0f) * 0.5f;
		weight = at_ratio > 0.0f ? MAX(0.0f, 1.0f - std::fabs(ratio - at_ratio) / 0.005f) : 0.0f;
	}
	if (weight == 0.0f) {
		x.mean_b = free_b;
		x.mean_ab = free_ab;
		return;
	}

	const bool lower = morph <= 0.5f;
	const float t = lower ? morph * 2.0f : (morph - 0.5f) * 2.0f;
	const float weights[3] = { lower ? 1.0f - t : 0.0f, lower ? t : 1.0f - t, lower ? 0.0f : t };
	const WaveHelper::WaveType types[3] = { bottom_waveform, middle_waveform, top_waveform };
	bool sub_a = false;
	for (int k = 0; k < 3; k++) {
		sub_a = sub_a || (weights[k] != 0.0f && types[k] == WaveHelper::SUB_SQUARE);
	}
	const bool half = !x.sync && std::fabs(at_ratio - std::round(at_ratio)) > 0.25f;
	const float end = sub_a || half ? 2.0f : 1.0f;

	// The first corner or step after `at` of a wave with this period.
	const auto corner = [pulse_width](float p_at, float p_period) {
		const float cycle = std::floor(p_at / p_period);
		const float width = (cycle + pulse_width) * p_period;
		return width > p_at + 1.0e-6f ? width : (cycle + 1.0f) * p_period;
	};
	static const float nodes[3] = { 0.1127017f, 0.5f, 0.8872983f }; // Gauss-Legendre
	static const float shares[3] = { 5.0f / 18.0f, 8.0f / 18.0f, 5.0f / 18.0f };
	float sum_b = 0.0f;
	float sum_ab = 0.0f;
	float at = 0.0f;
	for (int segment = 0; segment < 256 && at < end - 1.0e-6f; segment++) {
		float to = MIN(MIN(end, at + 0.125f), corner(at, 1.0f));
		if (sub_a) {
			to = MIN(to, corner(at, 2.0f));
		}
		const float start = x.sync ? std::floor(at + 1.0e-6f) : 0.0f; // Of B's run
		const float next = start + corner(at - start, 1.0f / at_ratio);
		if (next > at + 1.0e-6f) {
			to = MIN(to, next);
		}
		if (to <= at) {
			to = at + 1.0e-4f;
		}
		for (int n = 0; n < 3; n++) {
			const float p = at + (to - at) * nodes[n];
			const float b = WaveHelper::get_wave_sample((p - start) * at_ratio, shape, pulse_width);
			const float area = (to - at) * shares[n];
			sum_b += area * b;
			if (x.ring <= 0.0f) {
				continue;
			}
			float a = 0.0f;
			for (int k = 0; k < 3; k++) {
				if (weights[k] == 0.0f || types[k] == WaveHelper::SUPER_SAW || is_any_noise(types[k])) {
					continue;
				}
				a += weights[k] * (types[k] == WaveHelper::SUB_SQUARE ? WaveHelper::get_wave_sample(p * 0.5f, WaveHelper::SQUARE, pulse_width) : WaveHelper::get_wave_sample(p, types[k], pulse_width));
			}
			sum_ab += area * a * b;
		}
		at = to;
	}
	x.mean_b = free_b + weight * (sum_b / end - free_b);
	x.mean_ab = free_ab + weight * (sum_ab / end - free_ab);
}

float VAOscillatorEngine::next_colour(Extra::Noise &p_noise, WaveHelper::WaveType p_type, float p_increment) {
	switch (p_type) {
		case WaveHelper::PINK_NOISE: {
			// Paul Kellet's filter: -3 dB per octave within 0.5 dB.
			const float w = white(p_noise.rng);
			float *b = p_noise.pink;
			b[0] = 0.99886f * b[0] + w * 0.0555179f;
			b[1] = 0.99332f * b[1] + w * 0.0750759f;
			b[2] = 0.96900f * b[2] + w * 0.1538520f;
			b[3] = 0.86650f * b[3] + w * 0.3104856f;
			b[4] = 0.55000f * b[4] + w * 0.5329522f;
			b[5] = -0.7616f * b[5] - w * 0.0168980f;
			const float sum = b[0] + b[1] + b[2] + b[3] + b[4] + b[5] + b[6] + w * 0.5362f;
			b[6] = w * 0.115926f;
			return sum * (COLOUR_RMS * 0.6f);
		}
		case WaveHelper::BROWN_NOISE:
			p_noise.brown = p_noise.brown * extra->brown_pole + white(p_noise.rng) * extra->brown_gain;
			return p_noise.brown;
		case WaveHelper::PITCHED_NOISE: {
			// Sample and hold, with a PolyBLEP on each new value.
			const float step = MIN(p_increment * STEPS_PER_CYCLE, 1.0f);
			float value = p_noise.held + p_noise.pending;
			p_noise.pending = 0.0f;
			p_noise.clock += step;
			if (step > 0.0f && p_noise.clock >= 1.0f) {
				p_noise.clock -= 1.0f;
				const float after = MIN(p_noise.clock / step, 1.0f); // Samples from the step to the next one
				const float half = 0.5f * (p_noise.next - p_noise.held);
				value += half * after * after;
				p_noise.pending = -half * (1.0f - after) * (1.0f - after);
				p_noise.held = p_noise.next;
				p_noise.next = white(p_noise.rng);
			}
			return value;
		}
		default:
			return white(p_noise.rng);
	}
}

float VAOscillatorEngine::next_osc_b(int p_copy, float p_phase_a, float p_increment_a, float p_pulse_width) {
	Extra &x = *extra;
	const WaveHelper::WaveType wave = x.wave;
	const float pulse_width = CLAMP(p_pulse_width, 0.01f, 0.99f);
	// The sub square is a square an octave down; the super saw is one saw here
	// (unison makes the stack).
	const WaveHelper::WaveType shape = wave == WaveHelper::SUPER_SAW ? WaveHelper::SAW : (wave == WaveHelper::SUB_SQUARE ? WaveHelper::SQUARE : wave);
	// No higher than half the sample rate.
	const float dt = MIN(p_increment_a * x.ratio * (wave == WaveHelper::SUB_SQUARE ? 0.5f : 1.0f), 0.5f);
	const bool saw = shape == WaveHelper::SAW;
	const bool square = shape == WaveHelper::SQUARE || shape == WaveHelper::PULSE;
	const float jump_at_zero = saw ? -2.0f : (square ? 2.0f : 0.0f);

	float phase = x.phase[p_copy];
	float value = WaveHelper::get_wave_sample(phase, shape, pulse_width);
	// PolyBLEP over every step between this sample and the next: B's own and the
	// restart of the sync. `after` is the time from the step to the next sample.
	float pending = x.pending[p_copy];
	if (x.fresh_phase && phase < dt) {
		const float before = 1.0f - phase / dt;
		pending = -0.5f * jump_at_zero * before * before;
	}
	value += pending;
	pending = 0.0f;
	const auto step = [&](float p_after, float p_jump) {
		value += 0.5f * p_jump * p_after * p_after;
		pending -= 0.5f * p_jump * (1.0f - p_after) * (1.0f - p_after);
	};
	// B's own steps on the way from `from` over `length` cycles, which ends
	// `left` samples before the next sample.
	const auto run = [&](float p_from, float p_length, float p_left) {
		const float to = p_from + p_length;
		const auto cross = [&](float p_at, float p_jump) {
			if (p_from < p_at && to >= p_at) {
				step(MIN(p_left + (to - p_at) / dt, 1.0f), p_jump);
			}
		};
		if (saw) {
			cross(1.0f, jump_at_zero);
		} else if (square) {
			cross(pulse_width, -2.0f);
			cross(1.0f, jump_at_zero);
			cross(1.0f + pulse_width, -2.0f);
		}
	};
	if (dt > 0.0f) {
		if (x.sync && p_phase_a + p_increment_a >= 1.0f) {
			// A's cycle ends on the way to the next sample: B starts again there.
			const float left = CLAMP((p_phase_a + p_increment_a - 1.0f) / p_increment_a, 0.0f, 1.0f);
			const float length = (1.0f - left) * dt;
			run(phase, length, left);
			if (!is_any_noise(shape)) {
				const float before = WaveHelper::get_wave_sample(phase + length, shape, pulse_width);
				step(left, WaveHelper::get_wave_sample(0.0f, shape, pulse_width) - before);
			}
			run(0.0f, left * dt, 0.0f);
			phase = left * dt;
		} else {
			run(phase, dt, 0.0f);
			phase += dt;
		}
		if (phase >= 1.0f) {
			phase -= 1.0f;
		}
	}
	x.phase[p_copy] = phase;
	x.pending[p_copy] = pending;
	return value;
}

void VAOscillatorEngine::extra_sample(float morph_position, float pulse_width, float phase_increment, float &r_left, float &r_right) {
	Extra &x = *extra;
	Unison *u = unison.get();
	const bool lower = morph_position <= 0.5f;
	const float t = lower ? morph_position * 2.0f : (morph_position - 0.5f) * 2.0f;
	const float weights[3] = { lower ? 1.0f - t : 0.0f, lower ? t : 1.0f - t, lower ? 0.0f : t };
	const WaveHelper::WaveType types[3] = { bottom_waveform, middle_waveform, top_waveform };

	// What A has once for all copies: noise, and with unison the super saw.
	// Each colour moves on once a sample, heard or not.
	float colours[3] = {};
	for (int k = 0; k < 3; k++) {
		const WaveHelper::WaveType colour = static_cast<WaveHelper::WaveType>(WaveHelper::PINK_NOISE + k);
		if (types[0] == colour || types[1] == colour || types[2] == colour) {
			colours[k] = next_colour(x.noise_a, colour, phase_increment);
		}
	}
	float single_a = 0.0f;
	bool copied[3] = {};
	for (int k = 0; k < 3; k++) {
		if (types[k] == WaveHelper::NOISE) {
			single_a += weights[k] * (noise_state != 0 ? next_seeded_noise() : get_wave_sample(types[k], pulse_width));
		} else if (WaveHelper::is_voice_noise(types[k])) {
			single_a += weights[k] * colours[types[k] - WaveHelper::PINK_NOISE];
		} else if (weights[k] != 0.0f) {
			if (u != nullptr && types[k] == WaveHelper::SUPER_SAW) {
				single_a += weights[k] * get_wave_sample(types[k], pulse_width);
			} else {
				copied[k] = true;
			}
		}
	}
	// B's noise is once for all copies too.
	const bool noise_b = x.osc_b && is_any_noise(x.wave);
	const float single_b = noise_b ? next_colour(x.noise_b, x.wave, MIN(phase_increment * x.ratio, 1.0f)) : 0.0f;

	int count = 1;
	if (u != nullptr) {
		count = u->count;
		if (u->steps > 0) {
			u->steps--;
			for (int i = 0; i < count; i++) {
				u->left[i] = u->steps == 0 ? u->left_goal[i] : u->left[i] + u->left_step[i];
				u->right[i] = u->steps == 0 ? u->right_goal[i] : u->right[i] + u->right_step[i];
			}
		}
	}

	const float mix = x.mix;
	const float ring = x.ring;
	// The mean the copies share, taken out of each and added once (see
	// update_unison and update_shared_means).
	float dc = 0.0f;
	// Noise of A times noise of B is one for all copies too.
	float noise_product = 0.0f;
	if (u != nullptr) {
		dc = (1.0f - ring) * ((1.0f - mix) * u->dc + mix * x.mean_b) + ring * x.mean_ab;
		noise_product = single_a * single_b;
		if (x.fresh_phase && x.osc_b) {
			// Each copy's B starts where it would be had it run along with its A.
			const float ratio = x.ratio * (x.wave == WaveHelper::SUB_SQUARE ? 0.5f : 1.0f);
			for (int i = 0; i < count; i++) {
				x.phase[i] = WaveHelper::wrap_phase(u->phase[i] * ratio);
			}
		}
	}
	float left = 0.0f;
	float right = 0.0f;
	for (int i = 0; i < count; i++) {
		const float ratio = u != nullptr ? u->ratio[i] : 1.0f;
		const float dt = phase_increment * ratio;
		const float at = u != nullptr ? u->phase[i] : phase;
		const float sub_at = u != nullptr ? u->sub_phase[i] : sub_phase;
		const float b = x.osc_b && !noise_b ? next_osc_b(i, at, dt, pulse_width) : 0.0f;

		// Phase modulation of A by B. The PolyBLEP of A's steps is as wide as
		// the phase that is read moves in a sample, whichever way.
		const float blep_dt = phase_dt * ratio;
		float shift = 0.0f;
		float width = blep_dt;
		float sub_width = blep_dt * 0.5f;
		if (x.depth != 0.0f || x.last_shift[i] != 0.0f) {
			shift = x.depth * (b + single_b);
			const float moved = x.fresh_shift ? 0.0f : shift - x.last_shift[i];
			width = MIN(std::fabs(blep_dt + moved), 0.5f);
			sub_width = MIN(std::fabs(blep_dt * 0.5f + moved), 0.5f);
			x.last_shift[i] = shift;
		}
		float a = 0.0f;
		for (int k = 0; k < 3; k++) {
			if (!copied[k]) {
				continue;
			}
			if (types[k] == WaveHelper::SUB_SQUARE) {
				a += weights[k] * WaveHelper::get_wave_sample_bl(sub_at + shift, types[k], pulse_width, sub_width);
			} else if (types[k] == WaveHelper::SUPER_SAW) {
				float shifted[WaveHelper::SUPER_SAW_VOICES];
				for (int s = 0; s < WaveHelper::SUPER_SAW_VOICES; s++) {
					shifted[s] = shift == 0.0f ? super_phases[s] : WaveHelper::wrap_phase(super_phases[s] + shift);
				}
				a += weights[k] * WaveHelper::get_super_saw_sample_bl(shifted, pulse_width, width);
			} else {
				a += weights[k] * WaveHelper::get_wave_sample_bl(at + shift, types[k], pulse_width, width);
			}
		}
		// The crossfade from A to B, then towards A times B.
		float sample = (1.0f - ring) * ((1.0f - mix) * a + mix * b);
		if (ring != 0.0f) {
			sample += ring * ((a + single_a) * (b + single_b) - noise_product);
		}
		if (u != nullptr) {
			sample -= dc;
			left += sample * u->left[i];
			right += sample * u->right[i];
		} else {
			left = sample;
			right = sample;
		}
	}
	x.fresh_phase = false;
	x.fresh_shift = false;
	const float singles = dc + (1.0f - ring) * ((1.0f - mix) * single_a + mix * single_b) + ring * noise_product;
	r_left = left + singles;
	r_right = right + singles;
}

} // namespace godot
