#pragma once
#include "audio_stream_generator_engine.h"
#include "synth_note_context.h" // Include the full definition instead of forward declaration
#include <godot_cpp/classes/resource.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <atomic>

namespace godot {

class SynthVoice : public Resource {
	GDCLASS(SynthVoice, Resource);

private:
	// Written by the main thread (reserve) and the audio thread (start/finish).
	std::atomic<bool> active{ false };
	// For the allocator on the main thread, which must not look at `context`:
	// reservations the audio thread has not started yet (it counts them down),
	// and, if all the voice still does is ring out its effects, the frames since
	// its note ended (negative otherwise).
	std::atomic<int> pending_starts{ 0 };
	std::atomic<int32_t> rung_frames{ -1 };
	// Use PitchHelper's polynomial 2^(x/12) instead of std::pow for note pitch.
	// Constant per voice so the pitch path never changes between blocks.
	bool fast = true;
	Ref<AudioStreamGeneratorEngine> engine;
	Ref<SynthNoteContext> context;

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
	int64_t taken = 0; // Main thread only (see reserve())

	void follow_tail(float *out, int frames);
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
	SynthVoice();
	~SynthVoice();

	void set_engine(const Ref<AudioStreamGeneratorEngine> &p_engine);
	Ref<AudioStreamGeneratorEngine> get_engine() const;
	bool is_active() const;
	bool is_finished() const;

	// True while the voice is only ringing out its effects.
	bool has_active_tail() const;

	// Main thread: reserved for a note the audio thread has not started yet.
	bool is_reserved() const {
		return pending_starts.load(std::memory_order_acquire) > 0;
	}

	// Main thread, for stealing: how long the voice has only been ringing out,
	// in frames; negative while it still sounds or has a note waiting.
	int32_t get_rung_frames() const {
		return is_reserved() ? -1 : rung_frames.load(std::memory_order_relaxed);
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

	// Clear the context reference
	void clear_context() {
		context.unref();
	}

	// Main thread: mark the voice as taken so the allocator skips it until the
	// audio thread starts it (see SynthAudioStreamPlayback::start_voice).
	// p_taken is the player's count of voices handed out; only a player steals by it.
	void reserve(int64_t p_taken = 0) {
		pending_starts.fetch_add(1, std::memory_order_relaxed);
		active = true;
		taken = p_taken;
	}

	// Main thread: when the voice was last handed out, for stealing.
	int64_t get_taken() const { return taken; }

	// Audio thread: attach a new note context and make the voice audible. The
	// engine's note_start() runs here, so live and offline renders share it.
	void start(const Ref<SynthNoteContext> &p_context);

	// Only while the audio thread is not mixing this voice: frees it, and lets go
	// of its note, which reads as finished.
	void reset() {
		active = false;
		pending_starts = 0;
		rung_frames = -1;
		if (context.is_valid()) {
			context->drop();
			context.unref();
		}
	}

	PackedFloat32Array process_block(int buffer_size, double p_time);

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
	int screen(float *out, int frames, bool &r_flush_master);

	// Audio thread: renders `frames` samples into `out` without allocating
	// (process_block() is the scripting wrapper around it).
	void render(float *out, int frames, double p_time);
};

} // namespace godot
