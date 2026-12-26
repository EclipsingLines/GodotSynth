#pragma once
#include "audio_stream_generator_engine.h"
#include "synth_note_context.h" // Include the full definition instead of forward declaration
#include "synth_pan.h"
#include <atomic>
#include <godot_cpp/classes/resource.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>

namespace godot {

class SynthLayeredEngine;

class SynthVoice : public Resource {
	GDCLASS(SynthVoice, Resource);

private:
	// Written by the audio thread (start/finish), and by reset() while it is not mixing.
	std::atomic<bool> active{ false };
	// For the choice of a voice (SynthVoicePool::choose): if all the voice still
	// does is ring out its effects, the frames since its note ended (negative
	// otherwise); how loud it has been lately, as a peak that falls by 1/e in
	// LEVEL_SECONDS; and the number of its note in the pool's order of starts.
	int32_t rung_frames = -1;
	static constexpr double LEVEL_SECONDS = 0.02;
	float level = 0.0f;
	uint64_t order = 0;
	// Audio thread: see follow_pitch().
	float pitch_offset = 0.0f;
	bool pitch_sounds = false;
	// Use PitchHelper's polynomial 2^(x/12) instead of std::pow for note pitch.
	// Constant per voice so the pitch path never changes between blocks.
	bool fast = true;
	Ref<AudioStreamGeneratorEngine> engine;
	Ref<SynthNoteContext> context;
	// Where the voice is in the stereo field.
	SynthPan pan;
	// A glide time in seconds set for this voice, by a note or for all of them,
	// which counts instead of the configuration's once `set` is on: 0 too.
	struct Glide {
		SynthNoteValue seconds{ 0.0f };
		SynthNoteValue set{ 0.0f };
		void end_note() {
			seconds.end_note();
			set.end_note();
		}
	};
	std::shared_ptr<Glide> glide = std::make_shared<Glide>();

	// Audio thread only (see screen()). A muted voice still runs, so its note
	// ends and it is freed as usual; its output is silence until the next note.
	// Counted in frames, so that blocks split at events count the same.
	static constexpr int BAD_FRAMES_TO_MUTE = 1536;
	bool muted = false;
	int bad_frames = 0;
	int clean_frames = 0;
	float last_peak = 0.0f;
	// An effect was amplifying steeply (OutputStage::STEEP_GAIN) when the chain
	// last ran: the next note must not inherit its state.
	bool steep = false;
	float steep_peak = 0.0f; // What the voice was sending to the mix then
	bool flush_pending = false; // For the next screen()

	// The voice leaves the mix once what it puts out after its effects has been
	// below SILENT_OUTPUT for longer than the effects can go between two echoes
	// (their echo gap), and at the latest when an effect has rung on for far
	// longer than its tail length (self-oscillation).
	static constexpr float SILENT_OUTPUT = 1.0e-4f;
	static constexpr double SILENCE_MARGIN = 0.05; // Seconds on top of the echo gap
	static constexpr double LIMIT_SECONDS = 5.0; // Plus twice the tail length
	static constexpr double MAX_LIMIT_SECONDS = 600.0;
	static constexpr double LIMIT_FADE_SECONDS = 0.01;
	int64_t silent_frames = 0; // Since the last audible sample
	// The longest ring-out limit asked for since the note ended, in seconds.
	double ring_limit = 0.0;
	// The tail length as last asked for in this ring-out. Some effects search for
	// it, so not on every block: a ramp cuts blocks to 16 frames.
	float tail_seconds = 0.0f;

	// Note variation (synth_voice_variation.cpp). What this note has drawn, and
	// for which context and note_on().
	const SynthNoteContext *drawn_context = nullptr;
	uint32_t drawn_restarts = 0;
	float own_pitch = 0.0f; // Semitones
	float own_tone = 1.0f; // Factor on the cutoff
	float own_level = 1.0f; // Gain
	// The gain of a voice without effects (one with effects has it on their
	// input), on its way to gain_goal over gain_steps samples.
	float gain = 1.0f;
	float gain_goal = 1.0f;
	float gain_step = 0.0f;
	int gain_steps = 0;
	bool heard = false; // The voice sounds: a new gain is not taken at once
	bool layered = false; // The engine is a layered sound's or a kit's
	static constexpr double GAIN_GLIDE_SECONDS = 0.003;

	void roll_variation(const SynthNoteContext &p_note);
	void aim_level(float p_gain);
	void apply_gain(float *out, float *right, int frames);
	void follow_tail(float *out, float *right, int frames);
	void run_on();
	void leave();

	void clear_bad_state() {
		if ((muted || bad_frames > 0 || steep) && engine.is_valid()) {
			engine->reset_realtime();
		}
		// What went over full scale is still in the master effects.
		flush_pending = flush_pending || steep_peak > 1.0f;
		steep = false;
		steep_peak = 0.0f;
		muted = false;
		silent_frames = 0;
		ring_limit = 0.0;
		bad_frames = 0;
		clean_frames = 0;
		last_peak = 0.0f;
	}

protected:
	static void _bind_methods();

public:
	// Main thread: see SynthNoteContext::kept_by.
	uint64_t kept_by = 0;
	// Main thread, before the voice plays: the id of its SynthVoicePool (0 for
	// none), and its engine when that is a drum kit with choke groups.
	uint64_t pool_id = 0;
	SynthLayeredEngine *choker = nullptr;

	SynthVoice();
	~SynthVoice();

	void set_engine(const Ref<AudioStreamGeneratorEngine> &p_engine);
	Ref<AudioStreamGeneratorEngine> get_engine() const;
	// Audio thread: the same without taking a reference.
	AudioStreamGeneratorEngine *get_engine_ptr() const { return engine.ptr(); }
	static constexpr const char *GLIDE_NAME = "glide";
	static constexpr float MAX_GLIDE_SECONDS = 60.0f;

	// Main thread: AudioStreamGeneratorEngine::resolve_target(), "pan" and "glide".
	SynthTarget resolve_target(const String &p_name) const;
	// Audio thread.
	SynthPan &get_pan() { return pan; }
	float get_glide_time(float p_default) const { return glide->set.value > 0.0f ? glide->seconds.value : p_default; }
	bool is_active() const;
	bool is_finished() const;

	// True while the voice is only ringing out its effects.
	bool has_active_tail() const;

	// Audio thread, for the choice of a voice (see the members above). A note
	// that is over counts as ringing out.
	int32_t get_rung_frames() const {
		if (context.is_null() || context->get_note_state() < SynthNoteContext::NOTE_STATE_RELEASED) {
			return -1; // Also after note_on() on the same context, before it is rendered.
		}
		// Without effects nothing counts them, while an earlier note still fades.
		return MAX(rung_frames, 0);
	}
	float get_level() const { return level; }
	uint64_t get_order() const { return order; }
	void set_order(uint64_t p_order) { order = p_order; }
	bool is_released() const {
		return context.is_valid() && context->get_note_state() >= SynthNoteContext::NOTE_STATE_RELEASING;
	}
	// Audio thread: it has a note whose note_on() is still to come.
	bool is_waiting() const { return active && context.is_valid() && context->is_note_ready(); }
	bool waited = false; // For the load limit, which saw it waiting
	bool plays(const SynthNoteContext *p_context) const {
		return active && context.ptr() == p_context;
	}

	Ref<SynthNoteContext> get_context() {
		// Create a fresh context if needed
		if (context.is_null()) {
			context.instantiate();
		} else {
			// Reset the existing context
			context->reset();
		}
		rung_frames = -1;
		active = true;
		return context;
	}

	// Get the context without resetting it
	Ref<SynthNoteContext> get_current_context() const {
		return context;
	}
	// Audio thread: the same without taking a reference.
	SynthNoteContext *get_context_ptr() const { return context.ptr(); }

	// Clear the context reference
	void clear_context() {
		context.unref();
	}

	// Audio thread: the tempo for the block about to be rendered, which starts
	// at frame p_frame of the stream.
	void follow_tempo(const SynthTempo &p_tempo, int64_t p_frame, double p_rate) {
		if (context.is_null()) {
			return;
		}
		const double time = engine.is_valid() ? engine->get_next_sample_time(*context.ptr()) : context->get_absolute_time();
		context->set_beat_clock({ p_tempo, time, p_frame, p_rate, true });
		if (engine.is_valid()) {
			engine->set_tempo(p_tempo.bpm);
		}
	}

	// Audio thread: the pitch offset (semitones) for the block about to be rendered.
	// A note that sounds moves towards p_target by p_step of the way; one that
	// starts takes it at once, whatever the other voices do. p_ramp_offset, from a
	// pitch scale ramp, and the note's own bend are added as they are: no glide.
	void follow_pitch(float p_target, float p_step, float p_ramp_offset) {
		const bool sounds = context.is_valid() && context->get_note_state() != SynthNoteContext::NOTE_STATE_READY;
		if (sounds && pitch_sounds) {
			pitch_offset += (p_target - pitch_offset) * p_step;
			if (Math::abs(p_target - pitch_offset) < 0.001f) {
				pitch_offset = p_target;
			}
		} else {
			pitch_offset = p_target;
		}
		pitch_sounds = sounds;
		if (engine.is_valid()) {
			engine->set_pitch_offset(pitch_offset + p_ramp_offset + (context.is_valid() ? context->get_bend() : 0.0f));
		}
	}
	bool is_gliding(float p_target) const { return pitch_sounds && pitch_offset != p_target; }

	// Audio thread, a layer's voice: as start(), but the engine has had its
	// note_start() already and keeps what it was given since.
	void resume(const Ref<SynthNoteContext> &p_context) {
		heard = active;
		drawn_context = nullptr;
		context = p_context;
		rung_frames = -1;
		active = true;
		clear_bad_state();
	}
	// A layer's voice: free, and the context stays usable.
	void stop_now() { active = false; }

	// Audio thread: attach a new note context and make the voice audible. The
	// engine's note_start() runs here, so live and offline renders share it. A
	// note the voice still plays is cut off: its context reads as finished, and
	// the engine fades its sound out (AudioStreamGeneratorEngine::fade_out_note).
	// With p_keep_previous the note before is not dropped (mono: it is still held).
	void start(const Ref<SynthNoteContext> &p_context, bool p_keep_previous = false);
	// Audio thread, legato: an active voice goes on with another note, without a
	// new attack.
	void takeover(const Ref<SynthNoteContext> &p_context);

	// Only while the audio thread is not mixing this voice: frees it, and lets go
	// of its note, which reads as finished.
	void reset() {
		active = false;
		rung_frames = -1;
		level = 0.0f;
		drawn_context = nullptr;
		own_pitch = 0.0f;
		own_tone = 1.0f;
		own_level = 1.0f;
		if (engine.is_valid() && engine->has_effects()) {
			engine->get_effect_chain_ptr()->set_input_gain(1.0f, 0);
		}
		gain = gain_goal = 1.0f;
		gain_steps = 0;
		heard = false;
		if (context.is_valid()) {
			context->drop();
			context.unref();
		}
	}

	PackedFloat32Array process_block(int buffer_size, double p_time);

	// Audio thread: draws the note's variation if its note_on() has happened and
	// this has not been done, and gives the engine and the context its pitch and
	// tone. render() calls it; earlier only for who needs the pitch before that.
	void draw_variation();
	// Audio thread: for who renders the engine past the voice.
	float get_variation_gain() const { return gain; }

	// Audio thread: checks a block render() just produced, before it is mixed.
	// NaN, inf and runaway samples (OutputStage::silence_bad) are silenced and
	// the engine's state is cleared. The signal between the effects counts too
	// (EffectChain::take_levels()): the whole block is then bad. The voice is muted until its next note at
	// the first runaway, or once BAD_FRAMES_TO_MUTE frames of bad blocks have
	// piled up with less than a second of clean output between them. Returns the
	// number of bad samples.
	// Sets r_flush_master when the master effects hold a runaway's noise: it had
	// sent samples over full scale into the mix, or a later effect had been
	// saturating it, or the note now starting cut off a steep climb.
	// A stereo voice passes its right side too, as to render().
	int screen(float *out, int frames, bool &r_flush_master, float *right = nullptr);

	// Audio thread: renders `frames` samples into `out` without allocating
	// (process_block() is the scripting wrapper around it).
	// With is_stereo() the two sides go into `out` and `right`.
	void render(float *out, int frames, double p_time, float *right = nullptr);
	// Audio thread, a drum kit's choked piece: as render(), but its source has
	// stopped and only the effects go on, from the context time p_time.
	void ring(float *out, int frames, double p_time, float *right = nullptr);
	bool is_stereo() const { return engine.is_valid() && engine->is_stereo(); }
};

} // namespace godot
