#include "synth_level_tap.h"
#include "../effects/effect_chain.h"
#include "../mod/level/synth_level_mod_source.h"
#include "audio_stream_generator_engine.h"
#include "modulated_parameter.h"
#include "output_stage.h"
#include <cmath>

namespace godot {

namespace {

// How fast the mean squares follow the signal, before attack and release.
constexpr double SQUARE_SECONDS = 0.01;

void bind_parameters(const Dictionary &p_parameters, const std::shared_ptr<SynthLevelTap> &p_tap) {
	const Array values = p_parameters.values();
	for (int i = 0; i < values.size(); i++) {
		const Ref<ModulatedParameter> parameter = values[i];
		if (parameter.is_null()) {
			continue;
		}
		SynthLevelModSource *source = Object::cast_to<SynthLevelModSource>(parameter->get_mod_source().ptr());
		if (source != nullptr) {
			source->bind(p_tap);
		}
	}
}

} // namespace

int SynthLevelTap::add(int p_what, float p_attack_ms, float p_release_ms) {
	const int size = count.load(std::memory_order_relaxed);
	for (int i = 0; i < size; i++) {
		if (slots[i].what == p_what && slots[i].attack_ms == p_attack_ms && slots[i].release_ms == p_release_ms) {
			return i;
		}
	}
	if (size >= CAPACITY) {
		refused = true;
		return -1;
	}
	slots[size].what = p_what;
	slots[size].attack_ms = p_attack_ms;
	slots[size].release_ms = p_release_ms;
	count.store(size + 1, std::memory_order_release);
	return size;
}

void SynthLevelTap::feed(const float *p_mono, const float *p_side_left, const float *p_side_right, int p_count, int64_t p_position, float p_sample_rate) {
	if (p_position != next_position || p_sample_rate != rate) {
		// Another clock: nothing carries over.
		rate = p_sample_rate;
		bands.set_rate(rate);
		bands.reset();
		smoothing = (float)(1.0 - std::exp(-1.0 / (SQUARE_SECONDS * rate)));
		square_left = 0.0f;
		square_right = 0.0f;
		for (float &square : square_band) {
			square = 0.0f;
		}
		peak = 0.0f;
		for (Slot &slot : slots) {
			slot.envelope = 0.0f;
		}
		for (int64_t &held : steps) {
			held = 0;
		}
	}
	next_position = p_position + p_count;

	for (int i = 0; i < p_count; i++) {
		const float mono = p_mono != nullptr ? p_mono[i] : 0.0f;
		float left = mono + (p_side_left != nullptr ? p_side_left[i] : 0.0f);
		float right = mono + (p_side_right != nullptr ? p_side_right[i] : 0.0f);
		left = OutputStage::is_non_finite(left) ? 0.0f : CLAMP(left, -1.0e6f, 1.0e6f);
		right = OutputStage::is_non_finite(right) ? 0.0f : CLAMP(right, -1.0e6f, 1.0e6f);
		square_left += (left * left - square_left) * smoothing;
		square_right += (right * right - square_right) * smoothing;
		peak = std::fmax(peak, std::fmax(std::fabs(left), std::fabs(right)));
		float band[3];
		bands.tick(0.5f * (left + right), band[0], band[1], band[2]);
		for (int b = 0; b < 3; b++) {
			square_band[b] += (band[b] * band[b] - square_band[b]) * smoothing;
		}
		if ((p_position + i + 1) % GRID == 0) {
			step((p_position + i + 1) / GRID - 1);
		}
	}
}

void SynthLevelTap::step(int64_t p_step) {
	const int index = (int)(p_step % RING);
	const int size = count.load(std::memory_order_acquire);
	for (int i = 0; i < size; i++) {
		Slot &slot = slots[i];
		if (slot.rate != rate) {
			slot.rate = rate;
			const auto coefficient = [this](float p_ms) {
				return p_ms > 0.0f ? (float)(1.0 - std::exp(-GRID / (0.001 * p_ms * rate))) : 1.0f;
			};
			slot.attack = coefficient(slot.attack_ms);
			slot.release = coefficient(slot.release_ms);
		}
		float raw = 0.0f;
		if (slot.what == SynthMeter::LEVEL) {
			raw = std::sqrt(std::fmax(square_left, square_right));
		} else if (slot.what == SynthMeter::PEAK) {
			raw = peak;
		} else {
			raw = std::sqrt(square_band[slot.what - SynthMeter::LOW]);
		}
		slot.envelope += (raw - slot.envelope) * (raw > slot.envelope ? slot.attack : slot.release);
		if (slot.envelope < 1.0e-6f) {
			slot.envelope = 0.0f;
		}
		slot.values[index] = slot.envelope;
	}
	steps[index] = p_step + 1;
	peak = 0.0f;
}

float SynthLevelTap::read(int p_slot, int64_t p_frame) const {
	const int64_t at = p_frame - DELAY;
	const int64_t wanted = at / GRID - 1;
	if (at < GRID || p_slot < 0) {
		return 0.0f;
	}
	const int index = (int)(wanted % RING);
	return steps[index] == wanted + 1 ? slots[p_slot].values[index] : 0.0f;
}

void synth_bind_levels(const Ref<EffectChain> &p_chain, const std::shared_ptr<SynthLevelTap> &p_tap) {
	if (p_chain.is_null() || !p_tap) {
		return;
	}
	const TypedArray<SynthAudioEffect> effects = p_chain->get_effects();
	for (int i = 0; i < effects.size(); i++) {
		const Ref<SynthAudioEffect> effect = effects[i];
		if (effect.is_valid()) {
			bind_parameters(effect->get_parameters(), p_tap);
		}
		const Ref<SynthAudioEffect> right = p_chain->get_right_copy(i);
		if (right.is_valid()) {
			bind_parameters(right->get_parameters(), p_tap);
		}
	}
}

void synth_bind_levels(const Ref<AudioStreamGeneratorEngine> &p_engine, const std::shared_ptr<SynthLevelTap> &p_tap) {
	if (p_engine.is_null() || !p_tap) {
		return;
	}
	bind_parameters(p_engine->get_parameters(), p_tap);
	synth_bind_levels(p_engine->get_effect_chain(), p_tap);
	for (int i = 0; i < p_engine->get_part_count(); i++) {
		synth_bind_levels(p_engine->get_part(i), p_tap);
	}
}

} // namespace godot
