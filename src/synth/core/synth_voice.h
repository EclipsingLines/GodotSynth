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

	void clear_bad_state() {
		if ((muted || bad_frames > 0 || steep) && engine.is_valid()) {
			engine->reset_realtime();
		}
		// What went over full scale is still in the master effects.
		flush_pending = flush_pending || steep_peak > 1.0f;
		steep = false;
		steep_peak = 0.0f;
		muted = false;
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

	// Check if the voice has an active delay tail
	bool has_active_tail() const;

	Ref<SynthNoteContext> get_context() {
		// Create a fresh context if needed
		if (context.is_null()) {
			context.instantiate();
		} else {
			// Reset the existing context
			context->reset();
		}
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
	void reserve() {
		active = true;
	}

	// Audio thread: attach a new note context and make the voice audible.
	void start(const Ref<SynthNoteContext> &p_context) {
		// If the voice was stolen, its previous note is cut off: mark it
		// finished so callers waiting on is_note_finished() are not stuck.
		if (context.is_valid() && context != p_context) {
			context->set_note_state(SynthNoteContext::NOTE_STATE_FINISHED);
		}
		context = p_context;
		active = true;
		clear_bad_state();
	}

	void reset() {
		active = false;
		if (context.is_valid()) {
			context->reset();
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
