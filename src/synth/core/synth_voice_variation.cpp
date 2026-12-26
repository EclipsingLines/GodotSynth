// Note variation (SynthConfiguration's vary_pitch, vary_volume and vary_tone):
// SynthVoice's part of it, on the audio thread. It is the voice's work, so that
// every engine, each layer and each piece of a drum kit has it.
#include "audio_stream_generator_engine.h"
#include "modulated_parameter.h"
#include "synth_note_context.h"
#include "synth_voice.h"
#include <cmath>

namespace godot {

namespace {

// splitmix64, as SynthRandomModSource, but salted: the draws are not its own.
uint64_t mix(uint64_t p_value) {
	p_value += 0x9e3779b97f4a7c15ull;
	p_value = (p_value ^ (p_value >> 30)) * 0xbf58476d1ce4e5b9ull;
	p_value = (p_value ^ (p_value >> 27)) * 0x94d049bb133111ebull;
	return p_value ^ (p_value >> 31);
}

// 0 to 1
float number(uint64_t p_key, int p_index) {
	return (float)(mix(p_key + (uint64_t)p_index) >> 40) * (1.0f / 16777216.0f);
}

constexpr uint64_t SALT = 0x6e6f74652d766172ull;
// A layered sound draws apart from its first layer, which has the same note id.
constexpr uint64_t LAYERED_SALT = 0x6f757465722d7661ull;

} // namespace

void SynthVoice::draw_variation() {
	SynthNoteContext *note = context.ptr();
	// Before its note_on() there is no note yet.
	if (note == nullptr || engine.is_null() || note->is_note_ready()) {
		return;
	}
	const uint32_t restarts = note->restarts.load(std::memory_order_acquire);
	if (note != drawn_context || restarts != drawn_restarts) {
		drawn_context = note;
		drawn_restarts = restarts;
		// A silent note is nothing to hear: what still sounds stays as it is.
		if (!note->was_started_silent()) {
			const float before = own_pitch;
			roll_variation(*note);
			// A layer of a sounding mono voice glides from the pitch it had,
			// its own draw included.
			if (heard) {
				engine->shift_glide(before - own_pitch);
			}
		}
	}
	engine->set_variation_offset(own_pitch);
	note->pitch_variation = note->outer_pitch_variation + own_pitch;
	note->tone_factor = note->outer_tone_factor * own_tone;
	note->level_factor = note->outer_level_factor * own_level;
}

void SynthVoice::roll_variation(const SynthNoteContext &p_note) {
	const float semitones = engine->get_vary_semitones();
	const float volume = engine->get_vary_volume();
	const float tone = engine->get_vary_tone();
	own_pitch = 0.0f;
	own_tone = 1.0f;
	own_level = 1.0f;
	if (semitones > 0.0f || volume > 0.0f || tone > 0.0f) {
		// As SynthRandomModSource: a note sent with a "seed" repeats, any other
		// has its own. An engine with a "seed" says it itself, as its note_seed
		// is only set while it renders.
		const ModulatedParameter *seed_param = engine->get_seed_parameter();
		uint64_t seed = p_note.note_seed;
		if (seed_param != nullptr) {
			const float value = seed_param->get_base_value();
			seed = value >= 1.0f ? (uint64_t)MIN(value, 16777215.0f) : 0u;
		}
		const uint64_t id = seed != 0 ? (1ull << 63) | seed : (uint64_t)(p_note.value_id != 0 ? p_note.value_id : p_note.get_voice_id());
		const uint64_t key = mix(mix(id) ^ (layered ? LAYERED_SALT : SALT));
		own_pitch = semitones * (2.0f * number(key, 0) - 1.0f);
		// Only quieter: turning it on can never clip a mix that was fine.
		if (volume > 0.0f) {
			own_level = std::pow(10.0f, -volume * number(key, 1) / 20.0f);
		}
		if (tone > 0.0f) {
			own_tone = std::pow(2.0f, tone * (2.0f * number(key, 2) - 1.0f));
		}
	}
	// A layered sound leaves its level to the layers, so that it is ahead of
	// their effects too.
	aim_level(layered ? 1.0f : p_note.outer_level_factor * own_level);
}

// As a velocity: ahead of the voice's effects, so that what still rings in them
// from earlier notes keeps its level.
void SynthVoice::aim_level(float p_gain) {
	const int length = heard ? (int)(GAIN_GLIDE_SECONDS * engine->get_sample_rate()) : 0;
	if (engine->has_effects()) {
		engine->get_effect_chain_ptr()->set_input_gain(p_gain, length);
		return;
	}
	gain_goal = p_gain;
	if (length < 1 || p_gain == gain) {
		gain = p_gain;
		gain_steps = 0;
	} else {
		gain_steps = length;
		gain_step = (p_gain - gain) / (float)length;
	}
}

void SynthVoice::apply_gain(float *out, float *right, int frames) {
	int i = 0;
	for (; i < frames && gain_steps > 0; i++) {
		gain = --gain_steps == 0 ? gain_goal : gain + gain_step;
		out[i] *= gain;
		if (right != nullptr) {
			right[i] *= gain;
		}
	}
	for (; i < frames; i++) {
		out[i] *= gain;
		if (right != nullptr) {
			right[i] *= gain;
		}
	}
}

} // namespace godot
