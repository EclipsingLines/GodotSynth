#include "va_oscillator_engine.h"
#include "../core/modulated_parameter.h"
#include "../core/output_stage.h"
#include "../core/pitch_helper.h"
#include "../core/synth_note_context.h"
#include "va_synth_configuration.h"
#include <cmath>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/templates/pair.hpp>
#include <godot_cpp/variant/utility_functions.hpp>
#include <limits>

namespace godot {

void VAOscillatorEngine::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_bottom_waveform", "type"), &VAOscillatorEngine::set_bottom_waveform);
	ClassDB::bind_method(D_METHOD("get_bottom_waveform"), &VAOscillatorEngine::get_bottom_waveform);

	ClassDB::bind_method(D_METHOD("set_middle_waveform", "type"), &VAOscillatorEngine::set_middle_waveform);
	ClassDB::bind_method(D_METHOD("get_middle_waveform"), &VAOscillatorEngine::get_middle_waveform);

	ClassDB::bind_method(D_METHOD("set_top_waveform", "type"), &VAOscillatorEngine::set_top_waveform);
	ClassDB::bind_method(D_METHOD("get_top_waveform"), &VAOscillatorEngine::get_top_waveform);

	ClassDB::bind_method(D_METHOD("set_mod_update_rate", "rate"), &VAOscillatorEngine::set_mod_update_rate);
	ClassDB::bind_method(D_METHOD("get_mod_update_rate"), &VAOscillatorEngine::get_mod_update_rate);

	ClassDB::bind_method(D_METHOD("set_parameter", "name", "param"), &VAOscillatorEngine::set_parameter);
	ClassDB::bind_method(D_METHOD("get_parameter", "name"), &VAOscillatorEngine::get_parameter);
	ClassDB::bind_method(D_METHOD("get_parameters"), &VAOscillatorEngine::get_parameters);
}

VAOscillatorEngine::VAOscillatorEngine() :
		bottom_waveform(WaveHelper::SINE),
		middle_waveform(WaveHelper::TRIANGLE),
		top_waveform(WaveHelper::SAW),
		phase(0.0f),
		cached_morph_position(0.5f),
		cached_amplitude(0.0f),
		cached_pulse_width(0.5f),
		mod_update_rate(8) {
	reset_phases();
}

VAOscillatorEngine::~VAOscillatorEngine() {
}

float VAOscillatorEngine::get_frequency_for_note(float note) const {
	// A4 = 440Hz = MIDI note 69
	return 440.0f * std::pow(2.0f, (note - 69) / 12.0f);
}

void VAOscillatorEngine::reset_phases() {
	phase = 0.0f;
	sub_phase = 0.0f;
	for (int i = 0; i < WaveHelper::SUPER_SAW_VOICES; i++) {
		super_phases[i] = WaveHelper::get_super_saw_start_phase(i);
	}
}

void VAOscillatorEngine::advance_phases(float phase_increment) {
	phase += phase_increment;
	if (phase >= 1.0f) {
		phase -= 1.0f;
		// Only above the sample rate, where one step is not enough.
		if (phase >= 1.0f) {
			phase -= std::floor(phase);
		}
	}
	sub_phase += phase_increment * 0.5f;
	if (sub_phase >= 1.0f) {
		sub_phase -= 1.0f;
		// Only above the sample rate, where one step is not enough.
		if (sub_phase >= 1.0f) {
			sub_phase -= std::floor(sub_phase);
		}
	}
	for (int i = 0; i < WaveHelper::SUPER_SAW_VOICES; i++) {
		super_phases[i] += phase_increment * WaveHelper::get_super_saw_ratio(i);
		if (super_phases[i] >= 1.0f) {
			super_phases[i] -= 1.0f;
			// Only above the sample rate, where one step is not enough.
			if (super_phases[i] >= 1.0f) {
				super_phases[i] -= std::floor(super_phases[i]);
			}
		}
	}
}

float VAOscillatorEngine::get_wave_sample(WaveHelper::WaveType type, float pulse_width) const {
	// Band-limited (PolyBLEP) on the waveforms with hard steps.
	switch (type) {
		case WaveHelper::SUB_SQUARE:
			return WaveHelper::get_wave_sample_bl(sub_phase, WaveHelper::SUB_SQUARE, pulse_width, phase_dt * 0.5f);
		case WaveHelper::SUPER_SAW:
			return WaveHelper::get_super_saw_sample_bl(super_phases, pulse_width, phase_dt);
		default:
			return WaveHelper::get_wave_sample_bl(phase, type, pulse_width, phase_dt);
	}
}

float VAOscillatorEngine::get_blend_sample(WaveHelper::WaveType type, float pulse_width, bool heard) const {
	// Noise is drawn also where it is not heard: a draw left out would shift the
	// random sequence for every noise sample after it.
	return heard || type == WaveHelper::NOISE ? get_wave_sample(type, pulse_width) : 0.0f;
}

float VAOscillatorEngine::get_morphed_sample(float morph_position, float pulse_width) const {
	// Only the waveforms with a weight in the blend are computed.
	if (morph_position <= 0.5f) {
		// Morph between bottom and middle (0.0 to 0.5)
		float t = morph_position * 2.0f; // Scale to 0-1 range
		float bottom_sample = get_blend_sample(bottom_waveform, pulse_width, t != 1.0f);
		float middle_sample = get_blend_sample(middle_waveform, pulse_width, t != 0.0f);
		get_blend_sample(top_waveform, pulse_width, false);
		return bottom_sample * (1.0f - t) + middle_sample * t;
	} else {
		// Morph between middle and top (0.5 to 1.0)
		float t = (morph_position - 0.5f) * 2.0f; // Scale to 0-1 range
		get_blend_sample(bottom_waveform, pulse_width, false);
		float middle_sample = get_blend_sample(middle_waveform, pulse_width, t != 1.0f);
		float top_sample = get_blend_sample(top_waveform, pulse_width, t != 0.0f);
		return middle_sample * (1.0f - t) + top_sample * t;
	}
}

float VAOscillatorEngine::get_seeded_sample(float morph_position, float pulse_width) const {
	// The same blend, with the noise from this voice's generator. A copy, so that
	// the three functions above stay as notes without a seed need them: a test
	// for the seed in them measured slower.
	const bool lower = morph_position <= 0.5f;
	const float t = lower ? morph_position * 2.0f : (morph_position - 0.5f) * 2.0f;
	const WaveHelper::WaveType types[3] = { bottom_waveform, middle_waveform, top_waveform };
	const bool heard[3] = { lower && t != 1.0f, lower ? t != 0.0f : t != 1.0f, !lower && t != 0.0f };
	float samples[3];
	for (int i = 0; i < 3; i++) {
		samples[i] = types[i] == WaveHelper::NOISE ? next_seeded_noise() : get_blend_sample(types[i], pulse_width, heard[i]);
	}
	const int from = lower ? 0 : 1;
	return samples[from] * (1.0f - t) + samples[from + 1] * t;
}

void VAOscillatorEngine::set_parameter(const String &name, const Ref<ModulatedParameter> &param) {
	parameters[name] = param;
	refresh_note_start_params(parameters);

	ModulatedParameter *ptr = param.is_valid() ? param.ptr() : nullptr;
	if (name == VASynthConfiguration::PARAM_WAVEFORM) {
		param_waveform = ptr;
	} else if (name == VASynthConfiguration::PARAM_AMPLITUDE) {
		param_amplitude = ptr;
	} else if (name == VASynthConfiguration::PARAM_PITCH) {
		param_pitch = ptr;
	} else if (name == VASynthConfiguration::PARAM_PULSE_WIDTH) {
		param_pulse_width = ptr;
	} else if (name == VASynthConfiguration::PARAM_SEED) {
		param_seed = ptr;
	}
}

Ref<ModulatedParameter> VAOscillatorEngine::get_parameter(const String &name) const {
	if (parameters.has(name)) {
		return parameters[name];
	}
	return Ref<ModulatedParameter>();
}

Dictionary VAOscillatorEngine::get_parameters() const {
	return parameters;
}

PackedFloat32Array VAOscillatorEngine::process_block(int buffer_size, const Ref<SynthNoteContext> &context, const bool &use_fast_pitch) {
	// Scripting entry point. The mixer calls render() directly and doesn't allocate.
	PackedFloat32Array output_buffer;
	if (buffer_size <= 0) {
		return output_buffer;
	}
	output_buffer.resize(buffer_size);
	render(output_buffer.ptrw(), buffer_size, context, use_fast_pitch);
	return output_buffer;
}

void VAOscillatorEngine::render(float *out, int buffer_size, const Ref<SynthNoteContext> &context, bool use_fast_pitch) {
	if (!context.is_valid()) {
		std::fill(out, out + buffer_size, 0.0f);
		return;
	}
	SynthNoteContext *ctx = context.ptr();
	// note_on again on the same context is a new note.
	if (ctx->get_is_note_triggered()) {
		restart_note();
		apply_seed();
		ctx->note_seed = noise_state;
	}

	// The sample rate can change after construction (set_sample_rate).
	const float sample_rate_inv = 1.0f / sample_rate;

	// A seeded note has to be the same wherever its blocks begin, and a block
	// also ends at any event of another voice. So its modulated pitch is not
	// read once per block, but with the other parameters in the loop below,
	// which also makes a fast sweep smooth.
	const ModulationSource *pitch_source = param_pitch ? param_pitch->get_mod_source_ptr() : nullptr;
	const bool follow_pitch = pitch_source && (noise_state != 0 || pitch_source->needs_running_reads());
	float phase_increment = follow_pitch ? phase_dt : pitch_increment(context, use_fast_pitch);
	// A NaN or infinite pitch would stay in the phase accumulators for good, so
	// the phases hold still and everything it covers is reported as bad (see below).
	bool bad_pitch = OutputStage::is_non_finite(phase_increment);
	if (bad_pitch) {
		phase_increment = 0.0f;
	}
	if (!follow_pitch) {
		phase_dt = phase_increment;
	}

	// Calculate time increment per sample
	double time_increment = 1.0 * sample_rate_inv;
	double current_time = ctx->get_absolute_time();

	// Parameters are updated every mod_update_rate samples rather than every
	// sample, and at once when the note is released or a base value changed
	// (both happen between blocks).
	const float bases[4] = {
		param_waveform ? param_waveform->get_base_value() : 0.0f,
		param_amplitude ? param_amplitude->get_base_value() : 0.0f,
		param_pitch ? param_pitch->get_base_value() : 0.0f,
		param_pulse_width ? param_pulse_width->get_base_value() : 0.0f,
	};
	bool update_now = ctx->get_is_note_on() != mod_note_on;
	for (int k = 0; k < 4; k++) {
		update_now = update_now || bases[k] != mod_bases[k];
		mod_bases[k] = bases[k];
	}

	// One test in the loop for what a plain note never does: a bad pitch, or the
	// noise of a seed. A test of its own for the seed measured slower.
	const bool seeded = noise_state != 0;
	bool unusual = bad_pitch || seeded || glide_frames > 0;
	EffectChain *chain = effect_chain.is_valid() ? effect_chain.ptr() : nullptr;
	// Velocity 0 and negative notes are silent; the note still runs and ends.
	const float velocity = ctx->get_note() >= 0.0f && ctx->get_velocity() > 0.0f ? ctx->get_velocity() : 0.0f;

	for (int i = 0; i < buffer_size; i++) {
		// Update context time for this sample
		ctx->update_time(current_time);
		if (ctx->is_note_finished()) {
			ending.set_ended();
		}

		if (!ending.is_ended() && (update_now || mod_counter == 0)) {
			update_now = false;
			mod_note_on = ctx->get_is_note_on();
			if (param_waveform) {
				cached_morph_position = param_waveform->get_value(context);
			}
			if (param_amplitude) {
				cached_amplitude = param_amplitude->get_value(context); // ADSR
			}
			if (param_pulse_width) {
				cached_pulse_width = param_pulse_width->get_value(context);
			}
			if (follow_pitch) {
				phase_dt = pitch_increment(context, use_fast_pitch);
				bad_pitch = OutputStage::is_non_finite(phase_dt);
				phase_increment = bad_pitch ? 0.0f : phase_dt;
				unusual = bad_pitch || seeded || glide_frames > 0;
			}
			ending.judge(ctx, param_amplitude, param_amplitude ? cached_amplitude : 0.0f, sample_rate);
		}
		mod_counter = mod_counter + 1 < mod_update_rate ? mod_counter + 1 : 0;
		const float gain = ending.next_gain(ctx);

		// After the note only the effects run. The phases stop where it ended.
		if (ending.is_ended()) {
			last_gain = 0.0f;
			const float fading = next_fade_sample();
			out[i] = chain ? chain->process_sample(fading, context) : fading;
			current_time += time_increment;
			continue;
		}

		// Square and pulse waves turn a NaN phase or pulse width into a steady
		// -1 that the output check cannot see. Write NaN instead, so the voice
		// guard silences and counts it like any other bad sample. The effect
		// chain is not fed.
		float sample;
		if (unlikely(unusual || OutputStage::is_non_finite(cached_pulse_width))) {
			// A glide moves the pitch every mod_update_rate samples, counted from
			// its start, so that block sizes do not matter. Its end is exact.
			if (glide_frames > 0) {
				if (glide_pos % mod_update_rate == 0 || glide_pos >= glide_frames) {
					if (glide_pos >= glide_frames) {
						glide_offset = 0.0f;
						glide_frames = 0;
					} else {
						glide_offset = glide_from * (float)(1.0 - (double)glide_pos / (double)glide_frames);
					}
					ctx->set_glide_offset(glide_offset);
					phase_dt = pitch_increment(context, use_fast_pitch);
					bad_pitch = OutputStage::is_non_finite(phase_dt);
					phase_increment = bad_pitch ? 0.0f : phase_dt;
					unusual = bad_pitch || seeded || glide_frames > 0;
				}
				glide_pos++;
			}
			if (bad_pitch || OutputStage::is_non_finite(cached_pulse_width)) {
				last_gain = 0.0f;
				out[i] = std::numeric_limits<float>::quiet_NaN();
				advance_phases(phase_increment);
				current_time += time_increment;
				continue;
			}
			sample = seeded ? get_seeded_sample(cached_morph_position, cached_pulse_width)
							: get_morphed_sample(cached_morph_position, cached_pulse_width);
		} else {
			sample = get_morphed_sample(cached_morph_position, cached_pulse_width);
		}

		// Apply amplitude (including ADSR envelope)
		last_gain = cached_amplitude * velocity * gain;
		// Multiplied in this order: the rounding of the sound stays what it was.
		float output_sample = sample * cached_amplitude * velocity * gain + next_fade_sample();
		if (chain) {
			output_sample = chain->process_sample(output_sample, context);
		}
		out[i] = output_sample;

		advance_phases(phase_increment);

		// Increment time for next sample
		current_time += time_increment;
	}
	// The next block starts one sample on, not on this block's last sample.
	ctx->set_absolute_time(current_time);
}

float VAOscillatorEngine::pitch_increment(const Ref<SynthNoteContext> &context, bool use_fast_pitch) const {
	// Note plus pitch modulation, in semitones relative to A4 (MIDI 69).
	float semitones = context->get_note() - 69.0f + pitch_offset + glide_offset;
	if (param_pitch) {
		semitones += param_pitch->get_value(context);
	}
	const float frequency = use_fast_pitch
			? 440.0f * PitchHelper::fast_pitch_extended(semitones)
			: 440.0f * std::pow(2.0f, semitones / 12.0f);
	return frequency * (1.0f / sample_rate);
}

void VAOscillatorEngine::restart_note() {
	ending.reset();
	mod_counter = 0;
	mod_note_on = false;
	cached_morph_position = 0.5f;
	cached_amplitude = 0.0f;
	cached_pulse_width = 0.5f;
	last_gain = 0.0f; // Nothing of this note has been heard
}

void VAOscillatorEngine::apply_seed() {
	const float seed = param_seed ? param_seed->get_base_value() : 0.0f;
	if (!(seed >= 1.0f)) {
		noise_state = 0;
		return;
	}
	// Spread neighbouring seeds apart (splitmix32); the generator must not be 0.
	uint32_t x = static_cast<uint32_t>(seed) + 0x9e3779b9u;
	x = (x ^ (x >> 16)) * 0x85ebca6bu;
	x = (x ^ (x >> 13)) * 0xc2b2ae35u;
	x ^= x >> 16;
	noise_state = x != 0 ? x : 1u;
	reset_phases();
	// What earlier notes left in the effects would change this one. Not while a
	// stolen note is still fading through them: that would click.
	if (fade_frames == 0 && effect_chain.is_valid()) {
		effect_chain.ptr()->reset_realtime();
	}
}

float VAOscillatorEngine::next_seeded_noise() const {
	uint32_t x = noise_state; // xorshift32
	x ^= x << 13;
	x ^= x >> 17;
	x ^= x << 5;
	noise_state = x;
	return static_cast<float>(x >> 8) * (2.0f / 16777216.0f) - 1.0f;
}

void VAOscillatorEngine::fade_out_note() {
	if (ending.is_ended() || last_gain == 0.0f || OutputStage::is_non_finite(last_gain) || OutputStage::is_non_finite(cached_pulse_width)) {
		return;
	}
	// The note's own oscillator goes on for a few milliseconds, its level and
	// pitch held, under a raised cosine that starts at 1 with no slope.
	const int length = CLAMP((int)(STEAL_FADE_SECONDS * sample_rate), 1, (int)STEAL_FADE_CAPACITY);
	for (int i = 0; i < length; i++) {
		const float weight = 0.5f + 0.5f * std::cos((float)Math::PI * (float)i / (float)length);
		const float sample = noise_state == 0 ? get_morphed_sample(cached_morph_position, cached_pulse_width)
											  : get_seeded_sample(cached_morph_position, cached_pulse_width);
		steal_fade[(fade_start + i) % STEAL_FADE_CAPACITY] += sample * last_gain * weight;
		advance_phases(OutputStage::is_non_finite(phase_dt) ? 0.0f : phase_dt);
	}
	fade_frames = MAX(fade_frames, length);
	last_gain = 0.0f;
}

void VAOscillatorEngine::forget_output() {
	std::fill(steal_fade, steal_fade + STEAL_FADE_CAPACITY, 0.0f);
	fade_start = 0;
	fade_frames = 0;
	last_gain = 0.0f;
}

void VAOscillatorEngine::reset() {
	forget_output();
	reset_phases();
	restart_note();
	// No need to reset modulation sources - handled by ModulationContext

	// Reset the effect chain
	AudioStreamGeneratorEngine::reset();
}

void VAOscillatorEngine::reset_realtime() {
	// render() keeps non-finite values out of the phases; this is a fresh start
	// for the voice all the same.
	reset_phases();
	AudioStreamGeneratorEngine::reset_realtime();
}

void VAOscillatorEngine::note_start() {
	if (reset_phase_on_note) {
		reset_phases();
	}
	restart_note();
	AudioStreamGeneratorEngine::note_start();
}

Ref<AudioStreamGeneratorEngine> VAOscillatorEngine::duplicate() const {
	Ref<VAOscillatorEngine> new_engine = memnew(VAOscillatorEngine);

	// Copy waveform settings
	new_engine->set_bottom_waveform(bottom_waveform);
	new_engine->set_middle_waveform(middle_waveform);
	new_engine->set_top_waveform(top_waveform);
	new_engine->set_mod_update_rate(mod_update_rate);
	new_engine->set_reset_phase_on_note(get_reset_phase_on_note());

	// Copy sample rate
	new_engine->set_sample_rate(get_sample_rate());

	// Copy parameters
	Dictionary params = get_parameters();
	Array param_names = params.keys();
	for (int i = 0; i < param_names.size(); i++) {
		String name = param_names[i];
		Ref<ModulatedParameter> param = params[name];
		if (param.is_valid()) {
			Ref<ModulatedParameter> new_param = param->duplicate();
			new_engine->set_parameter(name, new_param);
		}
	}

	// Duplicate the effect chain
	Ref<EffectChain> effect_chain = get_effect_chain();
	if (effect_chain.is_valid()) {
		Ref<EffectChain> new_chain = effect_chain->duplicate();
		new_engine->set_effect_chain(new_chain);
	}

	return new_engine;
}

void VAOscillatorEngine::set_bottom_waveform(WaveHelper::WaveType p_type) {
	bottom_waveform = p_type;
}

WaveHelper::WaveType VAOscillatorEngine::get_bottom_waveform() const {
	return bottom_waveform;
}

void VAOscillatorEngine::set_middle_waveform(WaveHelper::WaveType p_type) {
	middle_waveform = p_type;
}

WaveHelper::WaveType VAOscillatorEngine::get_middle_waveform() const {
	return middle_waveform;
}

void VAOscillatorEngine::set_top_waveform(WaveHelper::WaveType p_type) {
	top_waveform = p_type;
}

WaveHelper::WaveType VAOscillatorEngine::get_top_waveform() const {
	return top_waveform;
}

void VAOscillatorEngine::set_mod_update_rate(int p_rate) {
	// Used as a modulus in process_block, so it must be at least 1.
	mod_update_rate = MAX(1, p_rate);
}

int VAOscillatorEngine::get_mod_update_rate() const {
	return mod_update_rate;
}

} // namespace godot
