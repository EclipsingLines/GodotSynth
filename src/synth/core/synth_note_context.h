#pragma once
#include "synth_tempo.h"
#include <atomic>
#include <cstdint>
#include <memory>
#include <godot_cpp/classes/resource.hpp>

namespace godot {

struct SynthTuningSlot;

/**
 * @brief Manages the state and timing information for a synthesizer note.
 *
 * SynthNoteContext tracks the lifecycle of a note from creation through
 * active playing, release, and eventual cleanup. It provides timing information
 * for modulation sources and maintains the note's current state.
 */
class SynthNoteContext : public Resource {
	GDCLASS(SynthNoteContext, Resource);

public:
	/**
	 * @brief States in the note lifecycle.
	 *
	 * Represents the different states a note can be in during its lifecycle:
	 * - READY: Initial state, note is ready to be played
	 * - ACTIVE: Note is currently playing
	 * - RELEASING: Note has been released and is in release phase
	 * - RELEASED: Note has completed its release phase
	 * - FINISHED: Note is completely finished and can be removed
	 */
	enum NoteState {
		NOTE_STATE_READY,
		NOTE_STATE_ACTIVE,
		NOTE_STATE_RELEASING,
		NOTE_STATE_RELEASED,
		NOTE_STATE_FINISHED
	};

	// Per note: a pitch bend and EXPRESSION_SLOTS free values, of which slot 0 is
	// the articulation. Each has a lane of its own for ramps.
	static constexpr int EXPRESSION_SLOTS = 4;
	static constexpr int BEND_LANE = EXPRESSION_SLOTS;
	static constexpr float MAX_BEND = 48.0f; // Semitones, either way
	static constexpr float MAX_EXPRESSION = 1.0e9f; // So that a ramp stays finite
	// A running ramp gives a new value on every frame of the playback's clock that
	// divides by this: one grid for all ramps, so that they cut the mix together.
	static constexpr int RAMP_BLOCK = 16;

	// A release still running this long after note-off is over. NoteEnding fades
	// the voice out just before.
	static constexpr double RELEASE_LIMIT_SECONDS = 5.0;

private:
	int64_t voice_id = 0; ///< Unique identifier for the voice playing this note
	uint64_t player_id = 0; ///< ObjectID of the AudioSynthPlayer that created this context (0 if none)
	std::shared_ptr<SynthTuningSlot> tuning_slot; ///< Of a queue_note() context, which has no player
	double absolute_time = 0.0; ///< Current absolute time in seconds
	double note_time = 0.0; ///< Time in seconds since note_on was called
	float note = 60.0; ///< MIDI note number (0-127)
	float velocity = 1.0f; ///< Note velocity (0.0-1.0)
	float articulation = 1.0f; ///< Note articulation (freely assignable)
	bool is_note_active = false; ///< Whether the note is currently active (not released)
	bool is_note_triggered = false; ///< Tracks if a note has just been triggered (true for first frame only)
	double note_on_time = 0.0; ///< Absolute time when note_on was called
	double note_off_time = -1.0; ///< Absolute time when note_off was called
	bool _is_releasing = false; ///< Whether the note is in release phase
	bool _is_fully_released = false; ///< Whether the note has fully released (amplitude below threshold)
	float release_level = 0.0f; ///< Amplitude level at the start of release
	float release_threshold = 0.001f; ///< When amplitude falls below this, consider fully released
	float current_amplitude = 1.0f; ///< Current amplitude of the note
	NoteState note_state = NOTE_STATE_READY; ///< Current state in the note lifecycle
	bool has_active_tail = false; ///< Whether the note has active effect tails (e.g., reverb, delay)
	bool started_silent = false; ///< note_on() was called with velocity 0 or a negative note
	bool dropped = false; ///< See drop()
	double end_time = 0.0; ///< Absolute time at which the note entered RELEASED or FINISHED
	SynthBeatClock beat_clock; ///< Of the stream; see set_beat_clock()
	double note_on_beat = NAN; ///< NaN until a clock is set after note_on()
	bool ended_held = false; ///< See was_ended_while_held()
	float glide_offset = 0.0f; ///< Semitones from the note to the pitch heard during a glide
	float sounding_note = NAN; ///< See get_sounding_note()

	// note_off() on a mono or legato note does not release it at once: see
	// set_releases_wait(). `asked_release` numbers the call that waits, 0 none.
	bool releases_wait = false;
	std::atomic<uint32_t> asked_release{ 0 };
	std::atomic<float> asked_time{ 0.0f };
	uint32_t releases_asked = 0; // Of the thread that calls note_off()

	// Each note_on() a context is given has a number, so that a bend or a value
	// stays with the note it was sent to, also while it waits in the queue.
	std::atomic<uint32_t> starts_asked{ 0 }; // The last one asked for
	std::atomic<uint32_t> started{ 0 }; // Of the note the context has now
	// The lanes belong to the note with this number. Written, like them, by the
	// audio thread (and by bend() of a context without a player).
	uint32_t values_of = 1;
	uint64_t mixer_id = 0; ///< Of the SynthOfflineMixer note (0 if none)
	int mixer_track = -1;
	float bend_semitones = 0.0f;
	float expression[EXPRESSION_SLOTS - 1] = {}; // Slots 1 and up
	struct NoteRamp {
		int64_t start = 0;
		int32_t length = 0;
		float from = 0.0f;
		float to = 0.0f;
	};
	NoteRamp ramps[EXPRESSION_SLOTS + 1];
	uint8_t running_ramps = 0; // A bit per lane

	float &lane_value(int p_lane) { return p_lane == BEND_LANE ? bend_semitones : (p_lane == 0 ? articulation : expression[p_lane - 1]); }
	// The lanes are still those of an earlier note.
	bool are_values_stale() const { return started.load(std::memory_order_relaxed) > values_of; }
	// The lanes start over for note p_number.
	void clear_note_values(uint32_t p_number);
	// A copy of a note reads what that was sent.
	void copy_note_values(const SynthNoteContext &p_note);
	// bend() and express().
	void send_to_lane(int p_lane, float p_value, float p_seconds);

	bool is_release_asked() const { return asked_release.load(std::memory_order_acquire) != 0; }
	// note_on() without withdrawing a waiting note_off().
	void start_again(float p_note, float p_velocity);

protected:
	static void _bind_methods();

public:
	// Audio thread: where this context's time stands on the playback's frame
	// clock, for sources that read what happened at a frame. Set by whatever
	// renders it, the only writer; frame -1: nothing has.
	struct FrameMap {
		int64_t frame = -1;
		double time = 0.0; // get_absolute_time() at `frame`
		float rate = 44100.0f;
		uint32_t restart = 0; // `restarts` when the map was made
	};
	FrameMap level_map;
	// Counts reset(), after which the time starts over and level_map is out of
	// date. note_on() may run on the main thread: it only bumps this.
	std::atomic<uint32_t> restarts{ 0 };

	/**
	 * @brief Constructor for SynthNoteContext.
	 *
	 * Initializes a new note context in the READY state.
	 */
	SynthNoteContext();

	/**
	 * @brief Destructor for SynthNoteContext.
	 */
	~SynthNoteContext();

	/**
	 * @brief Sets the voice ID for this note context.
	 * @param p_voice_id The unique identifier for the voice.
	 */
	void set_voice_id(const int64_t p_voice_id);

	/**
	 * @brief Gets the voice ID for this note context.
	 * @return The voice ID.
	 */
	int64_t get_voice_id() const;

	/**
	 * @brief Sets the absolute time for this context.
	 * @param p_time The absolute time in seconds.
	 */
	void set_absolute_time(double p_time);

	/**
	 * @brief Gets the absolute time for this context.
	 * @return The absolute time in seconds.
	 */
	double get_absolute_time() const;

	/**
	 * @brief Sets the note time (time since note_on).
	 * @param p_time The note time in seconds.
	 */
	void set_note_time(double p_time);

	/**
	 * @brief Gets the note time (time since note_on).
	 * @return The note time in seconds.
	 */
	double get_note_time() const;

	/**
	 * @brief Sets the release level (amplitude at start of release).
	 * @param p_release_level The release level (0.0-1.0).
	 */
	void set_release_level(float p_release_level);

	/**
	 * @brief Gets the release level.
	 * @return The release level (0.0-1.0).
	 */
	float get_release_level() const;

	/**
	 * @brief Sets the MIDI note number.
	 * @param p_note The MIDI note number (0-127).
	 */
	void set_note(float p_note);

	/**
	 * @brief Gets the MIDI note number.
	 * @return The MIDI note number.
	 */
	float get_note() const;

	/**
	 * @brief Sets the note velocity.
	 * @param p_velocity The velocity (0.0-1.0).
	 */
	void set_velocity(float p_velocity);

	/**
	 * @brief Gets the note velocity.
	 * @return The velocity (0.0-1.0).
	 */
	float get_velocity() const;

	/**
	 * @brief Sets the note articulation.
	 * @param p_articulation The articulation value.
	 */
	void set_articulation(float p_articulation);

	/**
	 * @brief Gets the note articulation.
	 * @return The articulation value.
	 */
	float get_articulation() const;

	// Semitones on top of the note, and slot p_slot (0 is the articulation), as
	// rendered last.
	float get_bend() const { return are_values_stale() ? 0.0f : bend_semitones; }
	float get_expression(int p_slot) const;
	// From a script: reach the value over p_seconds, through the player's event
	// queue. Without a player the value is set at once.
	void bend(float p_semitones, float p_seconds = 0.0f);
	void express(int p_slot, float p_value, float p_seconds = 0.0f);
	// Audio thread: from frame p_position on lane p_lane goes to p_value over
	// p_frames frames, from what it is there. p_number: the note it was sent to;
	// dropped when the context has a later one.
	void start_note_ramp(int p_lane, float p_value, int64_t p_position, int32_t p_frames, uint32_t p_number);
	// The thread that sends notes: the number of the last note_on() asked for,
	// and that of one queued as an event.
	uint32_t get_starts_asked() const { return starts_asked.load(std::memory_order_relaxed); }
	void set_starts_asked(uint32_t p_number) { starts_asked.store(p_number, std::memory_order_relaxed); }
	// note_on() of a queued event, with the number it was given.
	void note_on_numbered(float p_note, float p_velocity, uint32_t p_number);
	// Which SynthOfflineMixer track made the note.
	void set_mixer_track(uint64_t p_mixer_id, int p_track) {
		mixer_id = p_mixer_id;
		mixer_track = p_track;
	}
	bool is_of_mixer_track(uint64_t p_mixer_id, int p_track) const { return mixer_id == p_mixer_id && mixer_track == p_track; }
	// Audio thread, before a block that starts at p_position: the values it is
	// rendered with. Returns how many frames they hold, at most p_frames.
	int advance_note_ramps(int64_t p_position, int p_frames) {
		return running_ramps == 0 ? p_frames : step_note_ramps(p_position, p_frames);
	}
	int step_note_ramps(int64_t p_position, int p_frames);

	/**
	 * @brief Sets whether the note is active.
	 * @param p_on True if the note is active, false otherwise.
	 */
	void set_note_active(bool p_on);

	/**
	 * @brief Checks if the note is on (active).
	 * @return True if the note is on, false otherwise.
	 */
	bool get_is_note_on() const;

	/**
	 * @brief Checks if the note was just triggered.
	 * @return True if the note was just triggered, false otherwise.
	 */
	bool get_is_note_triggered() const;

	/**
	 * @brief Sets whether the note is on.
	 * @param p_on True if the note is on, false otherwise.
	 */
	void set_is_note_on(bool p_on) { is_note_active = p_on; }

	/**
	 * @brief Sets whether the note was just triggered.
	 * @param p_triggered True if the note was just triggered, false otherwise.
	 */
	void set_is_note_triggered(bool p_triggered) { is_note_triggered = p_triggered; }

	/**
	 * @brief Checks if the note is off.
	 * @return True if the note is off, false otherwise.
	 */
	bool is_note_off() const { return !is_note_active; }

	/**
	 * @brief Ends the note now, released or not: its amplitude is over.
	 *
	 * The state becomes RELEASED (FINISHED once any effect tail has rung out).
	 * A later note_off() does nothing.
	 */
	void end_note();

	// The note is gone without having been played to its end (its player's
	// stream stopped, or its voice was taken): finished at once, so that nothing
	// waits for it, and for good: a later note_on() does nothing.
	void drop();

	bool was_started_silent() const { return started_silent; }
	// True when the note's sound ended by itself while its key was still down.
	bool was_ended_while_held() const { return ended_held; }

	// The pitch the engine sounds, as a MIDI note number: glide, pitch modulation
	// and the player's pitch_scale included. The engine writes it on the audio
	// thread before its effects run; without one it is the note.
	float get_sounding_note() const { return std::isnan(sounding_note) ? note : sounding_note; }
	void set_sounding_note(float p_note) { sounding_note = p_note; }

	float get_glide_offset() const { return glide_offset; }
	void set_glide_offset(float p_semitones) { glide_offset = p_semitones; }

	// Audio thread: a layer's note stays with the sound's note p_note: its times,
	// beats and release, at a pitch p_semitones away. Velocity stays its own.
	void follow(const SynthNoteContext &p_note, float p_semitones);

	// Audio thread, mono and legato. This note goes on where p_old is: same
	// times and level, so that envelopes and LFOs run on. Keeps note and velocity.
	void continue_from(const SynthNoteContext &p_old);
	// The note is over at once and no voice plays it (again).
	void finish_now();

	// Main thread, before the audio thread gets the context. For a note of a mono
	// or legato voice: note_off() leaves the note as it is and only asks for the
	// release, which the audio thread does at the start of its next block. A
	// release in the middle of a block would reach the envelope before the hand-over
	// to a held note: a new attack, or the note-off fade taking that one along.
	void set_releases_wait(bool p_wait) { releases_wait = p_wait; }
	// Audio thread, between blocks: releases the note if a note_off() waits.
	void apply_asked_release();
	// Audio thread: note_off() that does not wait.
	void release_now(double p_time);
	// Audio thread: the note starts over, on the way back to it in mono.
	void restart() { start_again(note, velocity); }

	// What scripts read: a note_off() that waits counts as done. The C++ getters
	// of the same names say what is being rendered.
	bool get_is_key_down() const { return is_note_active && !is_release_asked(); }
	NoteState get_reported_state() const;
	double get_reported_note_off_time() const;
	bool get_reported_releasing() const { return _is_releasing || is_release_asked(); }
	/** @brief Absolute time at which the note's amplitude ended (RELEASED or FINISHED). */
	double get_end_time() const { return end_time; }

	// Audio thread, before a block: the tempo of the stream. Across a change the
	// beats passed since note_on() go on from where they are.
	void set_beat_clock(const SynthBeatClock &p_clock);
	// What a mix decides once per block, it decides on every STREAM_STEP-th frame
	// of the stream, where it ends a block whatever it was asked for: so the
	// sound is the same in any block sizes.
	static const int STREAM_STEP = 512;
	// Audio thread: false for a note that no mix has given its clock.
	bool is_on_stream() const { return beat_clock.stream; }
	// Audio thread: the frame of the stream at the current time, never negative.
	int64_t get_stream_frame() const {
		const int64_t frame = beat_clock.frame + (int64_t)std::llround((absolute_time - beat_clock.time) * beat_clock.rate);
		return frame > 0 ? frame : 0;
	}
	/** @brief Position of the music in beats at the current time. */
	double get_beat_position() const { return beat_clock.beat_at(absolute_time); }
	double get_beats_since_note_on() const {
		return std::isnan(note_on_beat) ? note_time * beat_clock.tempo.bpm / 60.0 : get_beat_position() - note_on_beat;
	}
	// The "seed" control a note was sent with, 0 for none. Set by the engine.
	uint32_t note_seed = 0;
	// Note variation, set by the voice before each block: semitones the note is
	// off by, and the factor on the voice filters' cutoff. outer_*: those of the
	// layered sound this note is a layer of (follow()).
	float pitch_variation = 0.0f;
	float tone_factor = 1.0f;
	float outer_pitch_variation = 0.0f;
	float outer_tone_factor = 1.0f;
	float level_factor = 1.0f; // vary_volume, for the layers to take on
	float outer_level_factor = 1.0f;
	// The engine plays on after the release, however long: the release limit
	// does not apply. Set by the engine (a sample's one-shot).
	bool rings_on = false;
	// Audio thread: as p_note, but never released. What a one-shot's parameters
	// read.
	void follow_held(const SynthNoteContext &p_note);
	// The id random values come from when it is not this note's own: a legato
	// note goes on with those of the note it took over from.
	int64_t value_id = 0;

	// Main thread: the playback that keeps a reference to this context, so that
	// the audio thread never holds the last one.
	uint64_t kept_by = 0;

	/**
	 * @brief Sets the note-on time.
	 * @param p_time The absolute time when note_on was called.
	 */
	void set_note_on_time(double p_time);

	/**
	 * @brief Gets the note-on time.
	 * @return The absolute time when note_on was called.
	 */
	double get_note_on_time() const;

	/**
	 * @brief Sets the note-off time.
	 * @param p_time The absolute time when note_off was called.
	 */
	void set_note_off_time(double p_time);

	/**
	 * @brief Gets the note-off time.
	 * @return The absolute time when note_off was called.
	 */
	double get_note_off_time() const;

	/**
	 * @brief Activates a note with the specified parameters.
	 * @param p_note The MIDI note number (0-127).
	 * @param p_velocity The velocity (0.0-1.0).
	 */
	void note_on(float p_note, float p_velocity);

	/**
	 * @brief Queues a note_on to be applied by the audio thread at the start of the next mixed block.
	 *
	 * Equivalent to AudioSynthPlayer.play_note_on_context(this, note, velocity).
	 * Falls back to note_on() if this context was not created by an AudioSynthPlayer
	 * (or that player no longer exists).
	 * @param p_note The MIDI note number (0-127).
	 * @param p_velocity The velocity (0.0-1.0).
	 */
	void note_on_deferred(float p_note, float p_velocity);
	// note_on() as scripts call it: the note is a key, tuned by the owning player.
	void note_on_key(float p_note, float p_velocity);

	/**
	 * @brief Queues a note_off to be applied by the audio thread, after any note_on queued before it.
	 *
	 * Equivalent to AudioSynthPlayer.play_note_off_context(this).
	 */
	void note_off_deferred();

	/**
	 * @brief Sets the ObjectID of the player that owns this context. Internal.
	 */
	void set_player_id(uint64_t p_player_id) { player_id = p_player_id; }
	uint64_t get_player_id() const { return player_id; }
	void set_tuning_slot(const std::shared_ptr<SynthTuningSlot> &p_slot) { tuning_slot = p_slot; }

	/**
	 * @brief Releases a note at the specified time.
	 * @param p_time The absolute time to release the note.
	 */
	void note_off(float p_time);

	/**
	 * @brief Updates the context's time and handles state transitions.
	 * @param p_absolute_time The new absolute time.
	 */
	void update_time(double p_absolute_time);

	/**
	 * @brief Starts the release phase for this note.
	 * @param p_time The absolute time to start the release.
	 */
	void start_release(double p_time);

	/**
	 * @brief Gets the current amplitude of the note.
	 * @return The current amplitude (0.0-1.0).
	 */
	float get_amplitude() const;

	/**
	 * @brief Updates the current amplitude of the note.
	 * @param amplitude The new amplitude value (0.0-1.0).
	 */
	void update_amplitude(float amplitude);

	/**
	 * @brief Checks if the note is in the release phase.
	 * @return True if the note is releasing, false otherwise.
	 */
	bool is_releasing() const;

	/**
	 * @brief Checks if the note has fully released.
	 * @return True if the note has fully released, false otherwise.
	 */
	bool is_fully_released() const;

	/**
	 * @brief Resets the release state of the note.
	 */
	void reset_release_state();

	/**
	 * @brief Resets the context to its initial state.
	 */
	void reset();

	/**
	 * @brief Sets the current state of the note.
	 * @param p_state The new state.
	 */
	void set_note_state(NoteState p_state);

	/**
	 * @brief Gets the current state of the note.
	 * @return The current state.
	 */
	NoteState get_note_state() const;

	/**
	 * @brief Gets the name of the current state as a string.
	 * @return The state name.
	 */
	String get_note_state_name() const;

	/**
	 * @brief Checks if the note is in the READY state.
	 * @return True if the note is ready, false otherwise.
	 */
	bool is_note_ready() const;

	/**
	 * @brief Checks if the note is in the ACTIVE state.
	 * @return True if the note is active, false otherwise.
	 */
	bool is_note_active_state() const; // Renamed to avoid conflict with existing is_note_active

	/**
	 * @brief Checks if the note is in the RELEASING state.
	 * @return True if the note is releasing, false otherwise.
	 */
	bool is_note_releasing() const;

	/**
	 * @brief Checks if the note is in the RELEASED state.
	 * @return True if the note is released, false otherwise.
	 */
	bool is_note_released() const;

	/**
	 * @brief Checks if the note is in the FINISHED state.
	 * @return True if the note is finished, false otherwise.
	 */
	bool is_note_finished() const;

	/**
	 * @brief Sets whether the note has active effect tails.
	 * @param p_has_tail True if the note has active tails, false otherwise.
	 */
	void set_has_active_tail(bool p_has_tail);

	/**
	 * @brief Checks if the note has active effect tails.
	 * @return True if the note has active tails, false otherwise.
	 */
	bool get_has_active_tail() const;
};

} // namespace godot
VARIANT_ENUM_CAST(SynthNoteContext::NoteState);
