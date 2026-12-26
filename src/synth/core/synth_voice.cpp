#include "synth_voice.h"
#include "../effects/effect_chain.h"
#include "../effects/synth_audio_effect.h"
#include "../layers/synth_layered_engine.h"
#include "audio_stream_generator_engine.h"
#include "modulated_parameter.h"
#include "modulation_source.h"
#include "output_stage.h"
#include "synth_note_context.h"
#include "synth_parameter_ramps.h"
#include <cmath>
#include <cstring>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {

void SynthVoice::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_engine", "engine"), &SynthVoice::set_engine);
	ClassDB::bind_method(D_METHOD("get_engine"), &SynthVoice::get_engine);

	ClassDB::bind_method(D_METHOD("is_active"), &SynthVoice::is_active);
	ClassDB::bind_method(D_METHOD("is_finished"), &SynthVoice::is_finished);
	ClassDB::bind_method(D_METHOD("has_active_tail"), &SynthVoice::has_active_tail);
	ClassDB::bind_method(D_METHOD("get_context"), &SynthVoice::get_context);
	ClassDB::bind_method(D_METHOD("get_current_context"), &SynthVoice::get_current_context);
	ClassDB::bind_method(D_METHOD("clear_context"), &SynthVoice::clear_context);

	ClassDB::bind_method(D_METHOD("process_block", "buffer", "time"), &SynthVoice::process_block);

	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "engine", PROPERTY_HINT_RESOURCE_TYPE, "AudioStreamGeneratorEngine"), "set_engine", "get_engine");
}

SynthVoice::SynthVoice() {
}

SynthVoice::~SynthVoice() {
}

void SynthVoice::start(const Ref<SynthNoteContext> &p_context, bool p_keep_previous) {
	// Before anything of the engine is reset: what it still plays. Not for a
	// voice that is about to be reset for having gone bad (clear_bad_state()).
	if (active && !muted && bad_frames == 0 && !steep && engine.is_valid()) {
		engine->fade_out_note();
	}
	// If the voice was taken, its previous note is cut off: mark it
	// finished so callers waiting on is_note_finished() are not stuck.
	if (context.is_valid() && context != p_context && !p_keep_previous) {
		context->drop();
	}
	context = p_context;
	drawn_context = nullptr;
	heard = active && level > SILENT_OUTPUT;
	waited = false;
	// A voice that is still heard moves to the new note's place, else it is there.
	pan.note_start(active && level > SILENT_OUTPUT);
	active = true;
	rung_frames = -1;
	level = 0.0f;
	pitch_sounds = false;
	glide->end_note();
	// First drop what a runaway left in the effects (a healthy voice keeps its
	// tails), then restart the modulation sources for the new note.
	clear_bad_state();
	if (engine.is_valid()) {
		engine->note_start();
	}
}

void SynthVoice::takeover(const Ref<SynthNoteContext> &p_context) {
	context = p_context;
	// A legato note goes on with what was drawn for the one before.
	if (drawn_context != nullptr) {
		drawn_context = p_context.ptr();
		drawn_restarts = p_context->restarts.load(std::memory_order_acquire);
	}
	pan.note_start(true);
	glide->end_note();
	rung_frames = -1;
	silent_frames = 0;
	ring_limit = 0.0;
	if (engine.is_valid()) {
		engine->note_takeover();
	}
}

void SynthVoice::set_engine(const Ref<AudioStreamGeneratorEngine> &p_engine) {
	engine = p_engine;
	layered = Object::cast_to<SynthLayeredEngine>(engine.ptr()) != nullptr;
	choker = Object::cast_to<SynthLayeredEngine>(engine.ptr());
	if (choker != nullptr && !choker->has_choke_groups()) {
		choker = nullptr;
	}
}

Ref<AudioStreamGeneratorEngine> SynthVoice::get_engine() const {
	return engine;
}

SynthTarget SynthVoice::resolve_target(const String &p_name) const {
	if (engine.is_null()) {
		return SynthTarget();
	}
	const SynthTarget target = engine->resolve_target(p_name);
	if (target.is_valid()) {
		return target;
	}
	if (p_name == SynthPan::NAME) {
		return pan.target();
	}
	if (p_name == GLIDE_NAME && engine->can_glide()) {
		SynthTarget result;
		result.pan = std::shared_ptr<SynthNoteValue>(glide, &glide->seconds); // Keeps both alive
		result.value = &glide->seconds;
		result.mark = &glide->set;
		result.lo = 0.0f;
		result.hi = MAX_GLIDE_SECONDS;
		result.note_scoped = true;
		return result;
	}
	return target;
}

bool SynthVoice::is_active() const {
	return active;
}

bool SynthVoice::is_finished() const {
	if (!active) {
		return true;
	}

	if (!context.is_valid()) {
		return false;
	}

	// Simply check if the note is in FINISHED state
	return context->is_note_finished();
}

bool SynthVoice::has_active_tail() const {
	if (!active || !context.is_valid() || !engine.is_valid() || !engine->has_effects()) {
		return false;
	}
	return context->get_note_state() >= SynthNoteContext::NOTE_STATE_RELEASED;
}

PackedFloat32Array SynthVoice::process_block(int buffer_size, double p_time) {
	PackedFloat32Array output_buffer;
	if (buffer_size <= 0) {
		return output_buffer;
	}
	output_buffer.resize(buffer_size);
	if (!is_stereo()) {
		render(output_buffer.ptrw(), buffer_size, p_time);
		return output_buffer;
	}
	// The mean of the two sides.
	PackedFloat32Array right;
	right.resize(buffer_size);
	float *out = output_buffer.ptrw();
	render(out, buffer_size, p_time, right.ptrw());
	for (int i = 0; i < buffer_size; i++) {
		out[i] = 0.5f * (out[i] + right[i]);
	}
	return output_buffer;
}

void SynthVoice::render(float *out, int frames, double p_time, float *right) {
	if (!active || !engine.is_valid() || !context.is_valid()) {
		std::memset(out, 0, sizeof(float) * frames);
		if (right != nullptr) {
			std::memset(right, 0, sizeof(float) * frames);
		}
		return;
	}

	// A note_on since the last block (also on the same context) is a new note.
	if (context->get_is_note_triggered()) {
		clear_bad_state();
	}

	// With effects the note stays RELEASED until follow_tail() has heard them out.
	context->set_has_active_tail(engine->has_effects());
	draw_variation();

	if (right != nullptr) {
		engine->render_stereo(out, right, frames, context, fast);
	} else {
		engine->render(out, frames, context, fast);
	}

	follow_tail(out, right, frames);
}

void SynthVoice::ring(float *out, int frames, double p_time, float *right) {
	EffectChain *chain = engine.is_valid() ? engine->get_effect_chain_ptr() : nullptr;
	if (!active || chain == nullptr || context.is_null()) {
		std::memset(out, 0, sizeof(float) * frames);
		if (right != nullptr) {
			std::memset(right, 0, sizeof(float) * frames);
		}
		return;
	}
	context->set_has_active_tail(true);
	const double seconds_per_sample = 1.0 / (double)engine->get_sample_rate();
	for (int i = 0; i < frames; i++) {
		context->update_time(p_time + i * seconds_per_sample);
		float left = 0.0f;
		float other = 0.0f;
		if (right != nullptr) {
			chain->process_stereo(left, other, context);
			right[i] = other;
		} else {
			left = chain->process_sample(left, context);
		}
		out[i] = left;
	}
	context->set_absolute_time(p_time + frames * seconds_per_sample);
	follow_tail(out, right, frames);
}

void SynthVoice::follow_tail(float *out, float *right, int frames) {
	if (gain != 1.0f || gain_steps > 0) {
		apply_gain(out, right, frames);
	}
	const bool over = context->get_note_state() >= SynthNoteContext::NOTE_STATE_RELEASED;
	if (!engine->has_effects()) {
		// Not while the sound of a note it was taken from is still fading.
		// A muted voice has nothing to wait for, as in the branch below.
		if (over && (muted || !engine->is_fading())) {
			leave();
		}
		return;
	}

	// NaN is not audible: screen() silences it.
	int last = frames - 1;
	while (last >= 0 && !(Math::abs(out[last]) >= SILENT_OUTPUT || (right != nullptr && Math::abs(right[last]) >= SILENT_OUTPUT))) {
		last--;
	}
	silent_frames = last < 0 ? silent_frames + frames : frames - 1 - last;
	if (!over) {
		// Also reached when note_on() on the same context starts over.
		rung_frames = -1;
		ring_limit = 0.0;
		return;
	}
	if (muted) {
		leave();
		return;
	}

	const double rate = engine->get_sample_rate();
	// Counted in samples from the note's end, so that block sizes do not matter.
	const int64_t since_end = (int64_t)Math::round((context->get_absolute_time() - context->get_end_time()) * rate);
	rung_frames = (int32_t)CLAMP(since_end, (int64_t)0, (int64_t)INT32_MAX);
	const int64_t fade = (int64_t)(LIMIT_FADE_SECONDS * rate);
	// The tail is asked for when the ring-out starts, in the block that holds each
	// TAIL_FRAMES-th frame of it (the same block whatever the block size), and on
	// every block once the limit is near.
	const int64_t every = SynthParameterRamps::TAIL_FRAMES;
	bool fresh = ring_limit <= 0.0 || since_end / every != (since_end - frames) / every || since_end + every > (int64_t)(ring_limit * rate) - fade;
	if (fresh) {
		tail_seconds = engine->get_tail_length();
	}

	bool muting = false;
	const float gaps = engine->get_echo_sum(muting);
	const auto hold_frames = [&](float p_tail) {
		return (int64_t)(((muting ? MAX(gaps, p_tail) : gaps) + SILENCE_MARGIN) * rate);
	};
	const int64_t quiet = MIN(silent_frames, since_end);
	int64_t hold = hold_frames(tail_seconds);
	if (muting && !fresh && quiet >= hold) {
		// About to leave: the tail may have grown since it was asked for.
		tail_seconds = engine->get_tail_length();
		hold = MAX(hold, hold_frames(tail_seconds));
	}
	if (quiet >= hold) {
		const int64_t after = MIN(quiet - hold, (int64_t)frames);
		std::memset(out + frames - after, 0, sizeof(float) * after);
		if (right != nullptr) {
			std::memset(right + frames - after, 0, sizeof(float) * after);
		}
		run_on();
		leave();
		return;
	}

	// The limit never shrinks during a ring-out: feedback or a delay time turned
	// down must not cut what still sounds. So it is asked for from the start.
	ring_limit = MAX(ring_limit, MIN(LIMIT_SECONDS + 2.0 * tail_seconds, MAX_LIMIT_SECONDS));
	const int64_t limit = (int64_t)(ring_limit * rate);
	if (since_end > limit - fade) {
		for (int i = 0; i < frames; i++) {
			const int64_t left = limit - (since_end - frames + i);
			const float gain = (float)CLAMP((double)left / (double)fade, 0.0, 1.0);
			out[i] *= gain;
			if (right != nullptr) {
				right[i] *= gain;
			}
		}
		if (since_end >= limit) {
			// Or the next note would start in the middle of the oscillation.
			engine->reset_realtime();
			leave();
		}
	}
}

// The effects of a voice that is about to go run on to the next STREAM_STEP-th
// frame of the stream, unheard: the next note that takes the voice finds them
// there, in whatever blocks the last one ended. Up to 511 samples of its effects
// for each voice that leaves, also inside a short block; a block that ends on
// that frame pays nothing.
void SynthVoice::run_on() {
	EffectChain *chain = engine->get_effect_chain_ptr();
	if (chain == nullptr) {
		return;
	}
	const int64_t step = SynthNoteContext::STREAM_STEP;
	const int frames = (int)((step - context->get_stream_frame() % step) % step);
	const double start = context->get_absolute_time();
	const double seconds_per_sample = 1.0 / (double)engine->get_sample_rate();
	const bool stereo = engine->is_stereo();
	for (int i = 0; i < frames; i++) {
		context->update_time(start + i * seconds_per_sample);
		float left = 0.0f;
		float right = 0.0f;
		if (stereo) {
			chain->process_stereo(left, right, context);
		} else {
			chain->process_sample(left, context);
		}
	}
	context->set_absolute_time(start);
}

void SynthVoice::leave() {
	context->set_has_active_tail(false);
	context->set_note_state(SynthNoteContext::NOTE_STATE_FINISHED);
	rung_frames = -1;
	active = false;
}

int SynthVoice::screen(float *out, int frames, bool &r_flush_master, float *right) {
	r_flush_master = flush_pending;
	flush_pending = false;
	bool runaway = false;
	float peak = 0.0f;
	int bad = OutputStage::silence_bad(out, frames, runaway, peak);
	if (right != nullptr) {
		bool right_runaway = false;
		float right_peak = 0.0f;
		bad = MAX(bad, OutputStage::silence_bad(right, frames, right_runaway, right_peak));
		peak = MAX(peak, right_peak);
		if (runaway || right_runaway) {
			runaway = true;
			std::memset(out, 0, sizeof(float) * frames);
			std::memset(right, 0, sizeof(float) * frames);
		}
	}

	// Read before reset_realtime() clears them.
	const EffectChain::Levels levels = engine.is_valid() ? engine->take_effect_levels() : EffectChain::Levels();
	// A later effect kept the output in range while the signal ran away.
	const bool hidden = levels.runaway && !runaway;
	if (levels.runaway || (levels.non_finite && bad == 0)) {
		runaway = runaway || levels.runaway;
		bad = bad > 0 ? bad : frames;
		std::memset(out, 0, sizeof(float) * frames);
		if (right != nullptr) {
			std::memset(right, 0, sizeof(float) * frames);
		}
	}

	if (bad > 0) {
		if (engine.is_valid()) {
			engine->reset_realtime();
			clean_frames = 0;
		}
		bad_frames = MIN(bad_frames + frames, BAD_FRAMES_TO_MUTE);
		if (runaway && !muted) {
			r_flush_master = r_flush_master || last_peak > 1.0f || (hidden && last_peak > 0.0f);
		}
		muted = muted || runaway || bad_frames >= BAD_FRAMES_TO_MUTE;
		last_peak = 0.0f;
		steep = false;
		steep_peak = 0.0f;
	} else {
		last_peak = peak;
		// A finished voice in its tail renders no samples: keep the last answer.
		if (levels.processed) {
			steep = levels.steep;
			steep_peak = steep && !muted ? peak : 0.0f;
		}
		if (bad_frames > 0 && engine.is_valid()) {
			clean_frames += frames;
			if (clean_frames >= (int)engine->get_sample_rate()) {
				bad_frames = 0;
			}
		}
	}

	if (muted) {
		std::memset(out, 0, sizeof(float) * frames);
		if (right != nullptr) {
			std::memset(right, 0, sizeof(float) * frames);
		}
		last_peak = 0.0f;
	}

	// Sample by sample, so that block sizes do not matter.
	const float keep = engine.is_valid() ? (float)std::exp(-1.0 / (LEVEL_SECONDS * engine->get_sample_rate())) : 0.0f;
	float loudness = level;
	for (int i = 0; i < frames; i++) {
		loudness = MAX(Math::abs(out[i]), loudness * keep);
		if (right != nullptr) {
			loudness = MAX(Math::abs(right[i]), loudness);
		}
	}
	// Flushed, to stay clear of denormals where no guard does.
	level = loudness > 1.0e-9f ? loudness : 0.0f;
	heard = level > SILENT_OUTPUT;
	return bad;
}

} // namespace godot
