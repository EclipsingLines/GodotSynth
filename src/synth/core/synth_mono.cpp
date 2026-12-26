// Mono and legato voices, and glide: SynthAudioStreamPlayback's part of it, on
// the audio thread. The state is in SynthVoicePool::MonoState.
//
// Rather than hooking note events, the notes' own state is read at the start of
// each block (an event always starts one), so that note_on() and note_off()
// called on a context directly work too.
//
// What a note's context reads as:
// - The sounding note: as in POLY.
// - A held note under another: active, not finished.
// - Released while under another, taken over after its release, pushed out of
//   the stack, or silent (velocity 0): finished at once.
// - A one-shot that ends by itself takes the held notes with it: the sound they
//   were under is over.
#include "audio_stream_generator_engine.h"
#include "synth_audio_stream_playback.h"
#include "synth_configuration.h"
#include <utility>

namespace godot {

namespace {

using MonoState = SynthVoicePool::MonoState;

void finish_held(MonoState &r_mono) {
	for (int i = 0; i < r_mono.held_count; i++) {
		r_mono.held[i]->finish_now();
		r_mono.held[i].unref();
	}
	r_mono.held_count = 0;
}

void push_held(MonoState &r_mono, const Ref<SynthNoteContext> &p_context) {
	if (r_mono.held_count == MonoState::HELD_NOTES) {
		r_mono.held[0]->finish_now();
		for (int i = 1; i < r_mono.held_count; i++) {
			std::swap(r_mono.held[i - 1], r_mono.held[i]);
		}
		r_mono.held_count--;
	}
	r_mono.held[r_mono.held_count++] = p_context;
}

bool is_playing_last(const SynthVoicePool &p_pool) {
	const MonoState &mono = p_pool.mono;
	return mono.sounding.is_valid() && p_pool.get_voice(mono.voice)->plays(mono.sounding.ptr());
}

// The pitch of the last note as heard now, a glide under way included.
float heard_pitch(const SynthVoicePool &p_pool) {
	const MonoState &mono = p_pool.mono;
	const AudioStreamGeneratorEngine *engine = p_pool.get_voice(mono.voice)->get_engine_ptr();
	if (!is_playing_last(p_pool)) {
		return mono.last_note + (mono.sounding.is_valid() ? mono.sounding->get_bend() : 0.0f);
	}
	// The note from its context: note_on() on it again changes it.
	return mono.sounding->get_note() + mono.sounding->pitch_variation + (engine != nullptr ? engine->get_glide_offset() + mono.sounding->get_bend() : 0.0f);
}

// The voice has p_context now: slides to its note from p_from, if it is to.
void start_glide(SynthVoicePool &r_pool, int p_voice, const Ref<SynthNoteContext> &p_context, float p_from, bool p_overlapped) {
	MonoState &mono = r_pool.mono;
	SynthVoice *voice = r_pool.get_voice(p_voice).ptr();
	AudioStreamGeneratorEngine *engine = voice->get_engine_ptr();
	// Now, so that the glide ends on the pitch this note has.
	voice->draw_variation();
	const float note = p_context->get_note() + p_context->pitch_variation;
	if (engine != nullptr && engine->can_glide()) {
		const bool glides = mono.has_last && (p_overlapped || r_pool.get_glide_always());
		engine->set_glide(glides ? p_from - (note + p_context->get_bend()) : 0.0f, glides ? voice->get_glide_time(r_pool.get_glide_time()) : 0.0f);
		p_context->set_glide_offset(engine->get_glide_offset());
	}
	mono.sounding = p_context;
	mono.voice = p_voice;
	mono.last_note = note;
	mono.has_last = true;
}

} // namespace

bool SynthAudioStreamPlayback::track_pool(const Ref<SynthVoicePool> &p_pool) {
	for (int i = 0; i < tracked_count; i++) {
		if (tracked_pools[i] == p_pool) {
			return true;
		}
	}
	if (tracked_count == TRACKED_POOLS) {
		return false; // Its note is played as a POLY one.
	}
	tracked_pools[tracked_count++] = p_pool;
	return true;
}

void SynthAudioStreamPlayback::wait_for_note(const Ref<SynthVoicePool> &p_pool, const Ref<SynthNoteContext> &p_context, int p_voice) {
	MonoState &mono = p_pool->mono;
	if (mono.waiting_count == MonoState::WAITING_NOTES) {
		// Asked for and never started: the oldest goes.
		if (mono.waiting[0].voice < 0) {
			mono.waiting[0].context->drop();
		}
		for (int i = 1; i < mono.waiting_count; i++) {
			std::swap(mono.waiting[i - 1], mono.waiting[i]);
		}
		mono.waiting_count--;
	}
	mono.waiting[mono.waiting_count].context = p_context;
	mono.waiting[mono.waiting_count].voice = p_voice;
	mono.waiting_count++;
}

void SynthAudioStreamPlayback::update_mono() {
	int kept = 0;
	for (int i = 0; i < tracked_count; i++) {
		update_pool(tracked_pools[i]);
		// A pool with nothing to wait for or go back to needs no looking after.
		if (!tracked_pools[i]->mono.is_idle()) {
			if (kept != i) {
				std::swap(tracked_pools[kept], tracked_pools[i]);
			}
			kept++;
		}
	}
	for (int i = kept; i < tracked_count; i++) {
		tracked_pools[i].unref();
	}
	tracked_count = kept;
}

void SynthAudioStreamPlayback::update_pool(const Ref<SynthVoicePool> &p_pool) {
	MonoState &mono = p_pool->mono;

	// note_off() called on a held or waiting note itself. That of the sounding
	// one was taken in by render(), with the other voices'.
	for (int i = 0; i < mono.held_count; i++) {
		mono.held[i]->apply_asked_release();
	}
	for (int i = 0; i < mono.waiting_count; i++) {
		mono.waiting[i].context->apply_asked_release();
	}

	// The sound the held notes are under is over (it ended by itself, or its
	// voice was lost).
	if (mono.held_count > 0 && (!is_playing_last(**p_pool) || !p_pool->get_voice(mono.voice)->is_active() || mono.sounding->was_ended_while_held())) {
		finish_held(mono);
	}
	// Held notes that were released.
	int held = 0;
	for (int i = 0; i < mono.held_count; i++) {
		if (mono.held[i]->get_is_note_on()) {
			if (held != i) {
				std::swap(mono.held[held], mono.held[i]);
			}
			held++;
		} else {
			mono.held[i]->finish_now();
		}
	}
	for (int i = held; i < mono.held_count; i++) {
		mono.held[i].unref();
	}
	mono.held_count = held;

	// Notes that have started since.
	int waiting = 0;
	for (int i = 0; i < mono.waiting_count; i++) {
		const Ref<SynthNoteContext> &context = mono.waiting[i].context;
		const int voice = mono.waiting[i].voice;
		if (context->is_note_ready()) {
			if (waiting != i) {
				std::swap(mono.waiting[waiting], mono.waiting[i]); // \p context moves too
			}
			waiting++;
		} else if (voice >= 0) {
			// POLY: it has its voice, only the glide is left to do.
			if (p_pool->get_voice(voice)->plays(context.ptr()) && !context->was_started_silent()) {
				start_glide(**p_pool, voice, context, heard_pitch(**p_pool), false);
			}
		} else if (!context->is_note_finished()) {
			mono_note(p_pool, context);
		}
	}
	for (int i = waiting; i < mono.waiting_count; i++) {
		mono.waiting[i].context.unref();
	}
	mono.waiting_count = waiting;
	// Controls of notes that are no longer waiting.
	int controls = 0;
	for (int i = 0; i < mono.control_count; i++) {
		if (mono.is_waiting(mono.controls[i].context)) {
			mono.controls[controls++] = mono.controls[i];
		}
	}
	mono.control_count = controls;

	// The sounding note was released: back to the last one still held.
	if (mono.held_count > 0 && is_playing_last(**p_pool) && !mono.sounding->get_is_note_on()) {
		Ref<SynthNoteContext> back;
		std::swap(back, mono.held[--mono.held_count]); // Moved, not counted
		mono_return(p_pool, back);
	}
}

// A note that has started in a mono or legato pool.
void SynthAudioStreamPlayback::mono_note(const Ref<SynthVoicePool> &p_pool, const Ref<SynthNoteContext> &p_context) {
	MonoState &mono = p_pool->mono;
	const Ref<SynthVoice> &voice = p_pool->get_voice(0);
	// A silent note is not played: it would take the sound of a held one.
	if (p_context->was_started_silent()) {
		p_context->finish_now();
		return;
	}
	const bool playing = is_playing_last(**p_pool) && mono.voice == 0 && voice->is_active();
	const bool holding = playing && (mono.sounding->get_is_note_on() || mono.held_count > 0);
	if (holding && !p_context->get_is_note_on()) {
		p_context->finish_now(); // Came and went between two blocks
		return;
	}
	const Ref<SynthNoteContext> previous = playing ? mono.sounding : Ref<SynthNoteContext>();
	if (previous == p_context) {
		return;
	}
	const float from = mono.has_last ? heard_pitch(**p_pool) : 0.0f;
	const AudioStreamGeneratorEngine *engine = voice->get_engine_ptr();
	const bool legato = holding && p_pool->get_voice_mode() == SynthConfiguration::VOICE_LEGATO && engine != nullptr && engine->can_take_over();
	if (legato) {
		p_context->continue_from(**previous);
		// The loudness must not jump.
		p_context->set_velocity(previous->get_velocity());
		voice->takeover(p_context);
	} else {
		start_voice(voice, p_context, previous.is_valid());
	}
	if (previous.is_valid()) {
		if (previous->get_is_note_on()) {
			push_held(mono, previous);
		} else {
			previous->finish_now();
		}
	}
	parameter_ramps.note_started(p_pool->get_id(), 0);
	for (int i = 0; i < mono.control_count; i++) {
		if (mono.controls[i].context == p_context.ptr()) {
			apply_note_control(p_pool, mono.controls[i].slot, p_context.ptr(), mono.controls[i].value);
		}
	}
	start_glide(**p_pool, 0, p_context, from, holding);
}

void SynthAudioStreamPlayback::mono_return(const Ref<SynthVoicePool> &p_pool, const Ref<SynthNoteContext> &p_context) {
	MonoState &mono = p_pool->mono;
	const Ref<SynthVoice> &voice = p_pool->get_voice(mono.voice);
	const Ref<SynthNoteContext> previous = mono.sounding;
	const float from = heard_pitch(**p_pool);
	const AudioStreamGeneratorEngine *engine = voice->get_engine_ptr();
	if (p_pool->get_voice_mode() == SynthConfiguration::VOICE_LEGATO && engine != nullptr && engine->can_take_over()) {
		p_context->continue_from(*previous.ptr());
		p_context->set_velocity(previous->get_velocity());
		voice->takeover(p_context);
	} else {
		// Not note_on(): a note_off() called on it just now must stay.
		p_context->restart();
		start_voice(voice, p_context, true);
	}
	previous->finish_now();
	parameter_ramps.note_started(p_pool->get_id(), mono.voice);
	start_glide(**p_pool, mono.voice, p_context, from, true);
}

void SynthAudioStreamPlayback::apply_note_control(const Ref<SynthVoicePool> &p_pool, int p_slot, const SynthNoteContext *p_context, float p_value) {
	const SynthTarget *parameter = p_pool->get_note_parameter(p_slot, p_context);
	if (parameter != nullptr) {
		parameter->set_for_note(p_value);
		if (!parameter->note_scoped) {
			parameter_ramps.note_control(p_pool->get_id(), parameter->value);
		}
	}
}

void SynthAudioStreamPlayback::release_held() {
	for (int i = 0; i < tracked_count; i++) {
		MonoState &mono = tracked_pools[i]->mono;
		finish_held(mono);
		// Started and not yet seen: released as a note with a voice is.
		for (int j = 0; j < mono.waiting_count; j++) {
			mono.waiting[j].context->release_now(mono.waiting[j].context->get_absolute_time());
		}
	}
}

void SynthAudioStreamPlayback::drop_tracked() {
	for (int i = 0; i < tracked_count; i++) {
		MonoState &mono = tracked_pools[i]->mono;
		for (int j = 0; j < mono.held_count; j++) {
			mono.held[j]->drop();
			mono.held[j].unref();
		}
		for (int j = 0; j < mono.waiting_count; j++) {
			mono.waiting[j].context->drop();
			mono.waiting[j].context.unref();
		}
		mono.held_count = 0;
		mono.waiting_count = 0;
		mono.control_count = 0;
		tracked_pools[i].unref();
	}
	tracked_count = 0;
	// Also pools with nothing left to look after: the last note must not be
	// freed by the next one, on the audio thread, or be glided from.
	for (const Ref<SynthVoicePool> &pool : kept_pools) {
		pool->mono.sounding.unref();
		pool->mono.has_last = false;
	}
}

} // namespace godot
