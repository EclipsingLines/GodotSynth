#include "synth_layered_engine.h"
#include "../core/synth_pan.h"
#include "../drum/synth_drum_kit_configuration.h"
#include "synth_layered_configuration.h"
#include <cmath>
#include <cstring>
#include <godot_cpp/core/class_db.hpp>

namespace godot {

// As the other engines: the engine's own parameters ("seed", "pitch") by name.
void SynthLayeredEngine::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_parameter", "name", "param"), &SynthLayeredEngine::set_parameter);
	ClassDB::bind_method(D_METHOD("get_parameter", "name"), &SynthLayeredEngine::get_parameter);
	ClassDB::bind_method(D_METHOD("get_parameters"), &SynthLayeredEngine::get_parameters);
}

void SynthLayeredEngine::add_part(const Part &p_part) {
	Part part = p_part;
	part.voice.instantiate();
	part.context.instantiate();
	if (part.engine.is_valid()) {
		part.voice->set_engine(part.engine);
		part.engine->set_sample_rate(sample_rate);
		part.gain = part.volume->get_base_value();
		part.seed = part.engine->resolve_parameter("seed").ptr();
		choke_groups |= part.choke;
		if (part.choke != 0) {
			reserve_choke(part);
		}
		stereo_part = stereo_part || part.engine->is_stereo();
		if (part.pan.is_valid()) {
			SynthPan::gains(part.pan->get_base_value(), part.left, part.right);
			stereo_part = stereo_part || part.pan->get_base_value() != SynthPan::CENTRE;
		}
	}
	parts.push_back(part);
}

void SynthLayeredEngine::set_parameter(const String &p_name, const Ref<ModulatedParameter> &p_param) {
	AudioStreamGeneratorEngine::set_parameter(p_name, p_param);
	if (p_name == "seed") {
		param_seed = p_param.ptr();
	} else if (p_name == "pitch") {
		param_pitch = p_param.ptr();
	}
}

// A note_on() since the layers were started, on this context too: a new note.
// Counted, not read from the trigger flag, which an update of the time clears.
// Not before note_on() has set the note up.
bool SynthLayeredEngine::is_start_needed(const SynthNoteContext &p_context, uint32_t p_restarts) const {
	return !p_context.is_note_ready() && (started ? p_restarts != handled_restarts : !p_context.is_note_finished());
}

void SynthLayeredEngine::start_new_note(SynthNoteContext *p_context) {
	if (started_outside) {
		return;
	}
	const uint32_t restarts = p_context->restarts.load(std::memory_order_acquire);
	if (took_over) {
		// A legato note goes on in the layers of the one before, unless that one
		// was never rendered.
		took_over = false;
		if (started && !p_context->get_is_note_triggered()) {
			handled_restarts = restarts;
			return;
		}
	}
	if (!is_start_needed(*p_context, restarts)) {
		return;
	}
	handled_restarts = restarts;
	start_layers(p_context, 0);
}

bool SynthLayeredEngine::is_start_due(const SynthNoteContext &p_context) {
	started_outside = true;
	return is_start_needed(p_context, p_context.restarts.load(std::memory_order_acquire));
}

uint32_t SynthLayeredEngine::start_due_note(SynthNoteContext *p_context, uint32_t p_blocked) {
	handled_restarts = p_context->restarts.load(std::memory_order_acquire);
	return start_layers(p_context, p_blocked);
}

void SynthLayeredEngine::choke(uint32_t p_groups) {
	for (Part &part : parts) {
		if ((part.choke & p_groups) == 0 || part.choked || part.left_out || !part.voice->is_active()) {
			continue;
		}
		part.choked = true;
		part.choke_left = choke_length;
		// Before the piece's effects, where it has any, so that they ring out.
		if (part.engine->has_effects()) {
			part.engine->get_effect_chain_ptr()->fade_input_out(choke_length);
		}
	}
}

// The fade of a choked piece is over: its note ends, and its source stops there.
void SynthLayeredEngine::end_choke(Part &r_part) {
	// Or the next hit of the voice would start from what it last put out.
	r_part.engine->forget_output();
	if (r_part.engine->has_effects()) {
		// The voice stays for what the effects still hold.
		r_part.context->end_note();
	} else {
		r_part.context->finish_now();
		r_part.voice->stop_now();
	}
}

void SynthLayeredEngine::open_choke(Part &r_part) {
	if (!r_part.choked) {
		return;
	}
	r_part.choked = false;
	r_part.choke_left = 0;
	if (r_part.engine->has_effects()) {
		r_part.engine->get_effect_chain_ptr()->open_input();
	}
}

// A new note on a choked piece's voice: what is left of the fade goes on under it.
void SynthLayeredEngine::take_choke(Part &r_part) {
	if (r_part.choked && r_part.choke_left > 0 && r_part.voice->is_active()) {
		fade_ahead(r_part);
	}
	open_choke(r_part);
}

void SynthLayeredEngine::fade_ahead(Part &r_part) {
	const int count = MIN(r_part.choke_left, (int)ahead_left.size());
	const bool two_sides = r_part.engine->is_stereo();
	EffectChain *chain = r_part.engine->has_effects() ? r_part.engine->get_effect_chain_ptr() : nullptr;
	if (chain != nullptr) {
		// The source with the fade on it, for the effects to hear under the new note.
		chain->begin_capture();
	}
	for (int done = 0; done < count; done += CHUNK) {
		const int frames = MIN(count - done, (int)CHUNK);
		if (two_sides) {
			r_part.engine->render_stereo(ahead_left.data() + done, ahead_right.data() + done, frames, r_part.context, true);
		} else {
			r_part.engine->render(ahead_left.data() + done, frames, r_part.context, true);
		}
	}
	const float *from_right = two_sides ? ahead_right.data() : ahead_left.data();
	if (chain != nullptr) {
		chain->end_capture();
		chain->add_input_tail(ahead_left.data(), from_right, count);
	} else {
		// What still waits of an earlier one moves to the front.
		const int waiting = tail_end - tail_at;
		for (int i = 0; i < (int)tail_left.size(); i++) {
			tail_left[i] = i < waiting ? tail_left[tail_at + i] : 0.0f;
			tail_right[i] = i < waiting ? tail_right[tail_at + i] : 0.0f;
		}
		for (int i = 0; i < count; i++) {
			const float gain = r_part.gain * r_part.voice->get_variation_gain() * (float)(r_part.choke_left - i) / (float)choke_length;
			tail_left[i] += ahead_left[i] * (gain * r_part.left);
			tail_right[i] += from_right[i] * (gain * r_part.right);
		}
		tail_at = 0;
		tail_end = MAX(waiting, count);
		r_part.voice->stop_now();
	}
	r_part.choke_left = 0;
	r_part.engine->forget_output();
}

void SynthLayeredEngine::reserve_choke(Part &r_part) {
	if ((int)ahead_left.size() < choke_length) {
		ahead_left.resize(choke_length);
		ahead_right.resize(choke_length);
		tail_left.resize(choke_length);
		tail_right.resize(choke_length);
	}
	if (r_part.engine->has_effects()) {
		r_part.engine->get_effect_chain_ptr()->reserve_input_tail(choke_length);
	}
}

// A new note: which layers play it is decided here, once.
uint32_t SynthLayeredEngine::start_layers(SynthNoteContext *p_context, uint32_t p_blocked) {
	started = true;
	uint32_t struck = 0;
	const float seed = param_seed != nullptr ? param_seed->get_base_value() : 0.0f;
	const bool seeded = seed >= 1.0f;
	p_context->note_seed = seeded ? (uint32_t)MIN(seed, 16777215.0f) : 0u;

	const int key = (int)std::floor(p_context->get_note() + 0.5f);
	const float velocity = CLAMP(p_context->get_velocity(), 0.0f, 1.0f);
	const int64_t id = p_context->value_id != 0 ? p_context->value_id : p_context->get_voice_id();
	for (size_t i = 0; i < parts.size(); i++) {
		Part &part = parts[i];
		if (part.engine.is_null()) {
			continue;
		}
		const bool sounds = part.voice->is_active();
		// A border at the end of the keyboard does not limit: a note above 127
		// plays, as on a plain sound.
		// A kit's piece has its one key instead, at the ends too.
		const bool in_keys = part.key >= 0 ? key == part.key : (part.key_low <= 0 || key >= part.key_low) && (part.key_high >= 127 || key <= part.key_high);
		const bool plays = part.enabled && !p_context->was_started_silent() && in_keys &&
				(part.choke & p_blocked) == 0 && velocity >= part.velocity_low && velocity <= part.velocity_high;
		struck |= plays ? part.choke : 0u;
		// A layer left out whose last note still rings gets a silent note, which
		// lets that one fade and ring out. One that is quiet costs nothing.
		if (!plays && !sounds) {
			continue;
		}
		take_choke(part);
		part.left_out = !plays;
		SynthNoteContext *note = part.context.ptr();
		note->note_on(p_context->get_note() + part.offset, plays ? p_context->get_velocity() : 0.0f);
		note->set_voice_id(p_context->get_voice_id());
		// Random sources of two layers must not draw the same numbers.
		const int64_t salt = part.salt >= 0 ? part.salt : (int64_t)i;
		note->value_id = id + (salt << 40);
		note->note_seed = 0;
		if (seeded) {
			// The first layer takes the seed as it is, so that it sounds as alone.
			const int64_t own = ((int64_t)p_context->note_seed - 1 + salt * 7919 * 1013) % 16777215 + 1;
			note->note_seed = (uint32_t)own;
			if (part.seed != nullptr) {
				part.seed->base_slot()->set_note((float)own);
			}
		}
		part.voice->resume(part.context);
		// A layer that sounds moves to the new note's volume without a step.
		if (plays && !sounds) {
			part.gain = CLAMP(part.volume->get_base_value(), 0.0f, SynthLayer::MAX_GAIN);
			if (part.pan.is_valid()) {
				SynthPan::gains(CLAMP(part.pan->get_base_value(), 0.0f, 1.0f), part.left, part.right);
			}
		}
	}
	return struck;
}

void SynthLayeredEngine::render_chunk(float *left, float *right, int frames, const Ref<SynthNoteContext> &context, bool use_fast_pitch) {
	SynthNoteContext *ctx = context.ptr();
	std::memset(left, 0, sizeof(float) * frames);
	if (right != nullptr) {
		std::memset(right, 0, sizeof(float) * frames);
	}

	// A note_on() from the main thread can arrive while this block is mixed. Such
	// a note has no layers yet: it is left as it is for the next block.
	const uint32_t at_start = ctx->restarts.load(std::memory_order_acquire);
	const bool handled = started && at_start == handled_restarts;

	// Counted as the virtual analog engine does, so that the layers' clocks and
	// this one agree to the bit: a float's inverse.
	const float inverse_rate = 1.0f / sample_rate;
	const double seconds_per_sample = 1.0 * inverse_rate;
	const double start = ctx->get_absolute_time();
	const float smoothing = (float)(1.0 - std::exp(-seconds_per_sample / GAIN_SECONDS));
	bool sounding = false;
	bool open = false; // A layer's note is not over yet
	bool rings_on = false; // A layer plays on after the release
	double ended_at = start;
	for (Part &part : parts) {
		if (part.engine.is_null() || !part.voice->is_active()) {
			continue;
		}
		SynthNoteContext *note = part.context.ptr();
		note->follow(*ctx, part.offset);
		// Ranges were decided at the start; the level follows the note's velocity.
		if (!part.left_out) {
			note->set_velocity(ctx->get_velocity());
		}
		const float bend = param_pitch != nullptr ? param_pitch->get_base_value() : 0.0f;
		part.engine->set_pitch_offset(pitch_offset + bend);
		float *side = right != nullptr && part.voice->is_stereo() ? layer_right : nullptr;
		// A choked piece's source goes as far as its fade and no further, whatever
		// the block size; after that only its effects run.
		const int fading = part.choked ? MIN(part.choke_left, frames) : 0;
		if (!part.choked) {
			part.voice->render(layer_left, frames, start, side);
		} else {
			const bool wet = part.engine->has_effects();
			if (fading > 0) {
				part.voice->render(layer_left, fading, start, side);
			}
			if (!wet) {
				// Without effects the fade is here (with them, before them).
				for (int i = 0; i < frames; i++) {
					const float left_of_it = i < fading ? (float)(part.choke_left - i) / (float)choke_length : 0.0f;
					layer_left[i] = i < fading ? layer_left[i] * left_of_it : 0.0f;
					if (side != nullptr) {
						layer_right[i] = i < fading ? layer_right[i] * left_of_it : 0.0f;
					}
				}
			}
			const bool ends = fading > 0 && fading == part.choke_left;
			part.choke_left -= fading;
			if (ends) {
				note->set_absolute_time(start + fading * seconds_per_sample);
				end_choke(part);
			}
			if (wet && part.choke_left == 0 && fading < frames) {
				part.voice->ring(layer_left + fading, frames - fading, start + fading * seconds_per_sample, side != nullptr ? side + fading : nullptr);
			}
		}
		const float *from_right = side != nullptr ? side : layer_left;

		const float volume = part.volume->get_base_value();
		// A volume that is not a number is heard as bad samples, as any parameter.
		const float goal = volume != volume ? volume : CLAMP(volume, 0.0f, SynthLayer::MAX_GAIN);
		float to_left = 1.0f;
		float to_right = 1.0f;
		if (right != nullptr && part.pan.is_valid()) {
			const float pan = part.pan->get_base_value();
			SynthPan::gains(pan == pan ? CLAMP(pan, 0.0f, 1.0f) : SynthPan::CENTRE, to_left, to_right);
		}
		float pan_left = part.left;
		float pan_right = part.right;
		const bool panned = right != nullptr && (to_left != 1.0f || to_right != 1.0f || pan_left != 1.0f || pan_right != 1.0f);
		float gain = part.gain;
		for (int i = 0; i < frames; i++) {
			if (gain != goal) {
				gain += (goal - gain) * smoothing;
				if (std::fabs(goal - gain) < 1.0e-5f || gain != gain) {
					gain = goal;
				}
			}
			if (panned) {
				pan_left += (to_left - pan_left) * smoothing;
				pan_right += (to_right - pan_right) * smoothing;
				if (std::fabs(to_left - pan_left) < 1.0e-5f && std::fabs(to_right - pan_right) < 1.0e-5f) {
					pan_left = to_left;
					pan_right = to_right;
				}
				left[i] += layer_left[i] * (gain * pan_left);
				right[i] += from_right[i] * (gain * pan_right);
				continue;
			}
			left[i] += layer_left[i] * gain;
			if (right != nullptr) {
				right[i] += from_right[i] * gain;
			}
		}
		part.left = pan_left;
		part.right = pan_right;
		// Do not keep a bad one.
		part.gain = gain == gain ? gain : 0.0f;

		if (part.choked && part.choke_left == 0 && !part.engine->has_effects()) {
			// On the sample the fade ended.
			ended_at = MAX(ended_at, start + fading * seconds_per_sample);
			continue;
		}

		sounding = sounding || part.voice->is_active();
		rings_on = rings_on || (part.voice->is_active() && note->rings_on && note->get_note_state() < SynthNoteContext::NOTE_STATE_RELEASED);
		if (note->get_note_state() < SynthNoteContext::NOTE_STATE_RELEASED) {
			open = true;
		} else {
			ended_at = MAX(ended_at, note->get_end_time());
		}
	}

	if (tail_at < tail_end) {
		const int count = MIN(frames, tail_end - tail_at);
		for (int i = 0; i < count; i++) {
			left[i] += tail_left[tail_at + i];
			if (right != nullptr) {
				right[i] += tail_right[tail_at + i];
			}
		}
		tail_at += count;
		sounding = true;
	}

	ctx->set_has_active_tail(sounding || has_effects());
	ctx->rings_on = rings_on;
	// For the effects on the sum of the layers.
	ctx->set_sounding_note(ctx->get_note() + pitch_offset + (param_pitch != nullptr ? param_pitch->get_base_value() : 0.0f) + glide_offset);
	EffectChain *chain = effect_chain.is_valid() ? effect_chain.ptr() : nullptr;
	const bool stereo_chain = right != nullptr;
	double time = start;
	for (int i = 0; i < frames; i++) {
		if (ctx->restarts.load(std::memory_order_relaxed) == at_start) {
			ctx->update_time(time);
			// The note is over once the last layer's is, on that very sample.
			if (handled && !open && time >= ended_at && !ctx->is_note_ready()) {
				ctx->end_note();
			}
		}
		if (chain != nullptr) {
			if (stereo_chain) {
				chain->process_stereo(left[i], right[i], context);
			} else {
				left[i] = chain->process_sample(left[i], context);
			}
		}
		time += seconds_per_sample;
	}
	if (ctx->restarts.load(std::memory_order_acquire) == at_start) {
		ctx->set_absolute_time(time);
	}

	if (glide_frames > 0) {
		glide_pos += frames;
		if (glide_pos >= glide_frames) {
			glide_offset = 0.0f;
			glide_frames = 0;
		} else {
			glide_offset = glide_from * (float)(1.0 - (double)(glide_pos - glide_pos % GLIDE_STEP) / (double)glide_frames);
		}
		ctx->set_glide_offset(glide_offset);
	}
}

// A glide holds one pitch for GLIDE_STEP frames of its own count, and ends on
// its frame: the same in any block sizes.
int SynthLayeredEngine::next_chunk(int p_left) const {
	int count = MIN(p_left, (int)CHUNK);
	if (glide_frames > 0) {
		count = (int)MIN((int64_t)count, (int64_t)MIN(GLIDE_STEP - glide_pos % GLIDE_STEP, glide_frames - glide_pos));
	}
	return MAX(count, 1);
}

void SynthLayeredEngine::render_stereo(float *left, float *right, int frames, const Ref<SynthNoteContext> &context, bool use_fast_pitch) {
	if (context.is_null()) {
		std::memset(left, 0, sizeof(float) * frames);
		std::memset(right, 0, sizeof(float) * frames);
		return;
	}
	start_new_note(context.ptr());
	for (int done = 0, count = 0; done < frames; done += count) {
		count = next_chunk(frames - done);
		render_chunk(left + done, right + done, count, context, use_fast_pitch);
	}
}

void SynthLayeredEngine::render(float *out, int frames, const Ref<SynthNoteContext> &context, bool use_fast_pitch) {
	if (context.is_null()) {
		std::memset(out, 0, sizeof(float) * frames);
		return;
	}
	start_new_note(context.ptr());
	const bool stereo = is_stereo();
	for (int done = 0, count = 0; done < frames; done += count) {
		count = next_chunk(frames - done);
		render_chunk(out + done, stereo ? mean_right : nullptr, count, context, use_fast_pitch);
		for (int i = 0; stereo && i < count; i++) {
			out[done + i] = 0.5f * (out[done + i] + mean_right[i]);
		}
	}
}

PackedFloat32Array SynthLayeredEngine::process_block(int buffer_size, const Ref<SynthNoteContext> &context, const bool &use_fast_pitch) {
	PackedFloat32Array output;
	if (buffer_size <= 0) {
		return output;
	}
	output.resize(buffer_size);
	render(output.ptrw(), buffer_size, context, use_fast_pitch);
	return output;
}

bool SynthLayeredEngine::is_stereo() const {
	if (stereo_part || pan_moved) {
		return true;
	}
	// A kit with every piece in the middle stays mono until a pan is moved.
	if (kit) {
		for (const Part &part : parts) {
			if (part.engine.is_valid() && part.pan->get_base_value() != SynthPan::CENTRE) {
				pan_moved = true;
				return true;
			}
		}
	}
	return false;
}

void SynthLayeredEngine::reset() {
	tail_at = tail_end = 0;
	for (Part &part : parts) {
		if (part.engine.is_valid()) {
			open_choke(part);
			part.engine->reset();
			part.voice->stop_now();
		}
	}
	AudioStreamGeneratorEngine::reset();
}

void SynthLayeredEngine::reset_realtime() {
	tail_at = tail_end = 0;
	for (Part &part : parts) {
		if (part.engine.is_valid()) {
			open_choke(part);
			part.engine->reset_realtime();
		}
	}
	AudioStreamGeneratorEngine::reset_realtime();
}

void SynthLayeredEngine::forget_output() {
	tail_at = tail_end = 0;
	for (Part &part : parts) {
		if (part.engine.is_valid()) {
			open_choke(part);
			part.engine->forget_output();
		}
	}
}

void SynthLayeredEngine::fade_out_note() {
	for (Part &part : parts) {
		// A choked piece goes on with its own fade (take_choke()).
		if (part.engine.is_valid() && part.voice->is_active() && !part.choked) {
			part.engine->fade_out_note();
		}
	}
}

bool SynthLayeredEngine::is_fading() const {
	if (tail_at < tail_end) {
		return true;
	}
	for (const Part &part : parts) {
		if (part.voice->is_active()) {
			return true;
		}
	}
	return false;
}

void SynthLayeredEngine::note_start() {
	started = false;
	took_over = false;
	AudioStreamGeneratorEngine::note_start();
	for (Part &part : parts) {
		if (part.engine.is_null()) {
			continue;
		}
		take_choke(part);
		if (!part.voice->is_active()) {
			part.engine->forget_output();
		}
		part.engine->note_start();
	}
}

void SynthLayeredEngine::note_takeover() {
	AudioStreamGeneratorEngine::note_takeover();
	took_over = true;
	for (Part &part : parts) {
		if (part.engine.is_valid()) {
			part.engine->note_takeover();
		}
	}
}

bool SynthLayeredEngine::can_take_over() const {
	// Each note of a kit is another drum.
	if (kit) {
		return false;
	}
	for (const Part &part : parts) {
		if (part.engine.is_valid() && !part.engine->can_take_over()) {
			return false;
		}
	}
	return true;
}

bool SynthLayeredEngine::can_glide() const {
	if (kit) {
		return false;
	}
	for (const Part &part : parts) {
		if (part.engine.is_valid() && !part.engine->can_glide()) {
			return false;
		}
	}
	return true;
}

void SynthLayeredEngine::set_glide(float p_from, float p_seconds) {
	AudioStreamGeneratorEngine::set_glide(p_from, p_seconds);
	for (Part &part : parts) {
		if (part.engine.is_valid() && part.engine->can_glide()) {
			part.engine->set_glide(p_from, p_seconds);
		}
	}
}

void SynthLayeredEngine::set_sample_rate(float p_sample_rate) {
	AudioStreamGeneratorEngine::set_sample_rate(p_sample_rate);
	choke_length = MAX(1, (int)std::lround(CHOKE_SECONDS * p_sample_rate));
	for (Part &part : parts) {
		if (part.engine.is_valid()) {
			part.engine->set_sample_rate(p_sample_rate);
			if (part.choke != 0) {
				reserve_choke(part);
			}
		}
	}
}

void SynthLayeredEngine::set_tempo(double p_bpm) {
	AudioStreamGeneratorEngine::set_tempo(p_bpm);
	for (Part &part : parts) {
		if (part.engine.is_valid()) {
			part.engine->set_tempo(p_bpm);
		}
	}
}

EffectChain::Levels SynthLayeredEngine::take_effect_levels() {
	EffectChain::Levels levels = AudioStreamGeneratorEngine::take_effect_levels();
	for (Part &part : parts) {
		if (part.engine.is_valid()) {
			const EffectChain::Levels own = part.engine->take_effect_levels();
			levels.processed = levels.processed || own.processed;
			levels.runaway = levels.runaway || own.runaway;
			levels.non_finite = levels.non_finite || own.non_finite;
			levels.steep = levels.steep || own.steep;
		}
	}
	return levels;
}

// A layer's effects and then the outer ones: their times add up.
float SynthLayeredEngine::get_tail_length() const {
	float longest = 0.0f;
	for (const Part &part : parts) {
		if (part.engine.is_valid()) {
			longest = MAX(longest, part.engine->get_tail_length());
		}
	}
	return longest + AudioStreamGeneratorEngine::get_tail_length();
}

float SynthLayeredEngine::get_echo_sum(bool &r_muting) const {
	float sum = AudioStreamGeneratorEngine::get_echo_sum(r_muting);
	float longest = 0.0f;
	for (const Part &part : parts) {
		if (part.engine.is_valid()) {
			bool muting = false;
			longest = MAX(longest, part.engine->get_echo_sum(muting));
			r_muting = r_muting || muting;
		}
	}
	return sum + longest;
}

bool SynthLayeredEngine::parse_part_name(const String &p_name, int &r_index, String &r_rest) const {
	return kit ? SynthDrumKitConfiguration::parse_piece_name(p_name, r_index, r_rest)
			   : SynthLayeredConfiguration::parse_layer_name(p_name, r_index, r_rest);
}

Ref<ModulatedParameter> SynthLayeredEngine::resolve_parameter(const String &p_name) const {
	int index = 0;
	String rest;
	if (!parse_part_name(p_name, index, rest)) {
		return AudioStreamGeneratorEngine::resolve_parameter(p_name);
	}
	if (index >= (int)parts.size() || parts[index].engine.is_null()) {
		return Ref<ModulatedParameter>();
	}
	if (rest == "volume") {
		return parts[index].volume;
	}
	if (kit && rest == "pan") {
		return parts[index].pan;
	}
	return parts[index].engine->resolve_parameter(rest);
}

SynthTarget SynthLayeredEngine::resolve_target(const String &p_name) const {
	int index = 0;
	String rest;
	if (parse_part_name(p_name, index, rest) && index < (int)parts.size() &&
			parts[index].engine.is_valid() && rest.get_slice(".", 0) != "volume" && !(kit && rest.get_slice(".", 0) == "pan")) {
		// The layer's own lookup also finds the right-hand copies of its effects.
		return parts[index].engine->resolve_target(rest);
	}
	return AudioStreamGeneratorEngine::resolve_target(p_name);
}

Ref<AudioStreamGeneratorEngine> SynthLayeredEngine::duplicate() const {
	Ref<SynthLayeredEngine> copy = memnew(SynthLayeredEngine);
	copy->set_reset_phase_on_note(reset_phase_on_note);
	copy->copy_note_variation(*this);
	copy->kit = kit;
	for (const Part &part : parts) {
		Part fresh = part;
		if (part.engine.is_valid()) {
			fresh.engine = part.engine->duplicate();
			fresh.volume = part.volume->duplicate();
			if (part.pan.is_valid()) {
				fresh.pan = part.pan->duplicate();
			}
			fresh.choked = false;
			fresh.choke_left = 0;
		}
		copy->add_part(fresh);
	}
	copy->set_sample_rate(sample_rate);
	copy->stereo_part = stereo_part;
	const Array names = parameters.keys();
	for (int i = 0; i < names.size(); i++) {
		const Ref<ModulatedParameter> param = parameters[names[i]];
		if (param.is_valid()) {
			copy->set_parameter(names[i], param->duplicate());
		}
	}
	if (effect_chain.is_valid()) {
		copy->set_effect_chain(effect_chain->duplicate());
	}
	return copy;
}

} // namespace godot
