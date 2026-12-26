#ifndef SYNTH_AUDIO_STREAM_PLAYBACK_H
#define SYNTH_AUDIO_STREAM_PLAYBACK_H

#include "../effects/effect_chain.h"
#include "modulated_parameter.h"
#include "synth_level_tap.h"
#include "synth_load_limit.h"
#include "synth_load_meter.h"
#include "synth_macros.h"
#include "synth_master_bus.h"
#include "synth_meter.h"
#include "synth_note_context.h"
#include "synth_parameter_ramps.h"
#include "synth_voice.h"
#include "synth_voice_pool.h"
#include "synth_tuning.h"
#include <atomic>
#include <godot_cpp/classes/audio_stream_generator.hpp>
#include <godot_cpp/classes/audio_stream_playback.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/typed_array.hpp>
#include <memory>
#include <mutex>
#include <utility>
#include <vector>

namespace godot {

class SynthConfiguration;

/**
 * @brief A note or parameter event handed from the main thread to the audio thread.
 *
 * Events are pushed by AudioSynthPlayer (main thread) and applied by
 * SynthAudioStreamPlayback::_mix (audio thread), in the order they were pushed.
 *
 * `frame` is the absolute mixer frame (the `mixed_frames` scale) at which the
 * event takes effect. An event stamped mid-block is applied exactly on that
 * frame; -1 means "at the start of the next block".
 *
 * GAIN_RAMP ramps one of the playback's output gains to `value` over
 * `ramp_frames` frames starting at `frame` (0 = a step). One that arrives late
 * still ends on `frame + ramp_frames` (see LATE_GAIN_RAMP_FRAMES).
 *
 * PITCH_RAMP does the same for the scale of the voices' pitch (see PITCH_SCALE_MIN).
 *
 * NOTE_EXPRESSION sends lane `lane` of `context` (an expression slot, or its pitch
 * bend) to `value` over `ramp_frames` frames from `frame` on; late as a PITCH_RAMP.
 *
 * SILENCE ends, on `frame`, every voice and empties the effects, and drops the notes
 * that were pushed before it (see `serial`), however late their frame is. Events pushed
 * after it are untouched, on the same frame too.
 */
struct SynthNoteEvent {
	enum Type {
		START_VOICE, ///< Attach `context` to `voice` and add the voice to the mix.
		START_NOTE, ///< Choose a voice of `pool` and attach `context` to it, or drop the note.
		SET_NOTE_PARAMETER, ///< Set control `slot` of the voice of `pool` that plays `context` to `value`.
		NOTE_ON, ///< Call context->note_on(note, velocity).
		NOTE_OFF, ///< Call context->note_off(context->get_absolute_time()).
		RELEASE_ALL, ///< Call note_off on the context of every voice in the mix.
		SET_PARAMETER, ///< Set every parameter of `targets` to `value`, ending their ramp.
		RAMP_PARAMETER, ///< Ramp the parameters of `targets` to `value` over `ramp_frames` frames, starting at `frame`.
		SET_MASTER_CHAIN, ///< Change to the master chain `chain` (`value` = its tail in seconds) over `ramp_frames` frames from `frame` on.
		GAIN_RAMP, ///< Ramp the output gain of stage `gain_stage` to `value` over `ramp_frames` frames, starting at `frame`.
		SET_MACRO, ///< Send macro `macro` to `value`, over its smoothing time or `ramp_frames` if longer, from `frame` on.
		SET_TEMPO, ///< The tempo is `bpm` from `frame` on; `beat` is the position at `anchor_frame`, or NaN to go on.
		PITCH_RAMP, ///< Ramp the pitch scale of the voices to `value` over `ramp_frames` frames, starting at `frame`.
		NOTE_EXPRESSION, ///< Ramp the bend or an expression slot of `context` (see SynthNoteContext).
		SILENCE, ///< Cut every voice and what rings in the effects, and drop the notes pushed before this.
		DROPPED, ///< A note's event that a SILENCE has cancelled: nothing happens.
	};

	Type type = START_VOICE;
	int64_t frame = -1;
	uint32_t serial = 0; // The order of the pushes, set by the playback
	Ref<SynthVoice> voice;
	Ref<SynthNoteContext> context;
	std::shared_ptr<SynthParameterSet> targets;
	// START_NOTE and SET_NOTE_PARAMETER: the voices to choose from.
	Ref<SynthVoicePool> pool;
	// SET_MASTER_CHAIN: the new chain going in. The audio thread leaves a chain
	// it is done with here, for a producer thread to let go of (collect_locked()).
	// The producer side keeps a reference too (kept_chains).
	Ref<EffectChain> chain;
	float note = 0.0f;
	float velocity = 0.0f;
	float value = 0.0f;
	double bpm = 0.0; // SET_TEMPO
	double beat = 0.0; // SET_TEMPO
	int64_t anchor_frame = 0; // SET_TEMPO: may be before the stream's start
	union {
		uint32_t chain_number = 0; // SET_MASTER_CHAIN
		uint32_t note_start; // NOTE_ON and NOTE_EXPRESSION: see SynthNoteContext::starts_asked
	};
	uint8_t gain_stage = 0; // GAIN_RAMP
	uint8_t macro = 0; // SET_MACRO: the slot
	uint8_t lane = 0; // NOTE_EXPRESSION
	union {
		int32_t ramp_frames = 0; // GAIN_RAMP, PITCH_RAMP, RAMP_PARAMETER, SET_MASTER_CHAIN
		int32_t slot; // SET_NOTE_PARAMETER
	};
};

class SynthAudioStreamPlayback : public AudioStreamPlayback {
	GDCLASS(SynthAudioStreamPlayback, AudioStreamPlayback)

public:
	static const int MAX_ACTIVE_VOICES = 64;
	static const int EVENT_QUEUE_SIZE = 1024; // Must be a power of two.
	static const int PENDING_EVENT_CAPACITY = 2048;
	// Slots that only note-offs may take, so that a queue filled by notes can still end them.
	static const int RELEASE_RESERVE = 128;
	// _mix renders in chunks of at most this many frames into fixed buffers,
	// so it never allocates whatever block size the mixer asks for.
	static const int MIX_CHUNK = 512;
	static_assert(MIX_CHUNK == SynthNoteContext::STREAM_STEP, "render() ends a chunk on every STREAM_STEP-th frame.");
	// Output gains that ramp independently and multiply. The first is the one a
	// plain gain ramp sets; cues use the others for layers, bound gains and ducking.
	static const int GAIN_STAGES = 4;
	// A gain ramp that arrives late is shortened to end on time, but not below this.
	static const int LATE_GAIN_RAMP_FRAMES = 256;
	// The fade of a voice the load limit sheds: that of a stolen note.
	static constexpr float SHED_FADE_SECONDS = 0.003f;
	// The range a pitch scale ramp is clamped to.
	static constexpr float PITCH_SCALE_MIN = 0.01f;
	static constexpr float PITCH_SCALE_MAX = 4.0f;
	// A running pitch scale ramp gives the voices a new pitch every this many
	// frames, counted from its start, so that block sizes do not matter.
	static const int PITCH_RAMP_BLOCK = 16;

	// The sum over the playbacks of the process (see SynthStats). The counters
	// include those of playbacks that have been freed.
	struct Totals {
		double dsp_load = 0.0;
		double dsp_load_peak = 0.0;
		int64_t voices = 0;
		int64_t playbacks = 0; // Rendering now
		int64_t stolen_notes = 0;
		int64_t late_events = 0;
		int64_t clipped_samples = 0;
		int64_t non_finite_samples = 0;
		int64_t ramp_overflows = 0;
		int64_t pending_events = 0;
		int64_t shed_notes = 0;
		int64_t limited_playbacks = 0;

		void add_counters(const SynthAudioStreamPlayback &p_playback);
	};
	static Totals get_totals();

private:
	std::shared_ptr<SynthTuningSlot> tuning_slot;
	Ref<AudioStreamGenerator> generator;

	// Voices currently being mixed. Owned by the audio thread only: the main
	// thread never touches this list, it pushes START_NOTE or START_VOICE events instead.
	// Kept in start order (index 0 is the oldest), fixed size, no allocation.
	Ref<SynthVoice> active_voices[MAX_ACTIVE_VOICES];
	int active_voice_count = 0;
	std::atomic<int> voices_published{ 0 }; // Copy of active_voice_count for other threads

	SynthLoadMeter load_meter;
	// The load limit (synth_load_limit.h). Audio thread, but for the atomics and
	// the slot, which is set when the playback is made.
	const int load_slot;
	std::atomic<bool> load_shedding{ true };
	std::atomic<int> voice_limit_published{ 0 }; // 0: none
	std::atomic<int64_t> shed_notes{ 0 };
	SynthLoadEstimate load_estimate;
	SynthLoadLimiter load_limiter;
	int64_t limited_at = 0; // The end of the last block under a limit, 0: none
	int pool_size = 0; // The polyphony of the pool that last chose a voice
	// What still has to be heard of the voices shed, rendered ahead: those in the
	// centre, and the sides of the others.
	float shed_mono[MIX_CHUNK];
	float shed_left[MIX_CHUNK];
	float shed_right[MIX_CHUNK];
	int shed_pos = 0;
	int shed_length = 0;

	void begin_limit(float p_limit);
	void end_limit();
	void follow_limit(float p_limit, int64_t p_end_nsec, double p_block_load, double p_block_seconds);
	void shed_voice(int p_index);
	// The voices the limit counts: all but those that wait for their note_on().
	int count_limited_voices() const;
	// Set by render_offline(): its blocks are not timed, so no load and no totals.
	std::atomic<bool> offline{ false };
	std::atomic<bool> retired{ false }; // See retire()

	// Note event ring buffer. Multiple producers (serialised by
	// `producer_mutex`, never taken on the audio thread), single lock-free
	// consumer (the audio thread in _mix).
	SynthNoteEvent event_queue[EVENT_QUEUE_SIZE];
	std::atomic<uint32_t> event_write_index{ 0 };
	std::atomic<uint32_t> event_read_index{ 0 };
	std::mutex producer_mutex;
	uint32_t push_serial = 0; // Guarded by producer_mutex

	// A reference to everything the queued events point at, so that the audio
	// thread never lets go of the last one and nothing is freed there. Guarded by
	// producer_mutex; emptied of what only they still hold (collect_locked()).
	// `serial` marks what is in these lists already (see kept_by).
	const uint64_t serial;
	std::vector<Ref<SynthNoteContext>> kept_contexts;
	std::vector<Ref<SynthVoice>> kept_voices; // Those of START_VOICE events
	std::vector<Ref<SynthVoicePool>> kept_pools;
	std::vector<std::shared_ptr<SynthParameterSet>> kept_sets;
	std::vector<Ref<EffectChain>> kept_chains; // Master chains, as long as the bus has them
	size_t collect_at = 64;
	// Notes cut off or not played because every voice was busy.
	std::atomic<int64_t> stolen_notes{ 0 };

	void keep_locked(const SynthNoteEvent &p_event);
	void collect_locked();

	// Events whose frame is still ahead, sorted by frame ascending, stable for equal frames.
	// Audio thread only. Fixed size: nothing allocates.
	SynthNoteEvent pending_events[PENDING_EVENT_CAPACITY];
	int pending_count = 0;
	std::atomic<int64_t> late_events{ 0 };
	// Samples the output stage had to limit, and NaN/inf samples silenced.
	std::atomic<int64_t> clipped_samples{ 0 };
	std::atomic<int64_t> non_finite_samples{ 0 };
	// Output stage settings: written by the main thread, read once per chunk.
	std::atomic<float> headroom_gain{ 1.0f };
	std::atomic<bool> soft_clip{ false };
	// master_bus.is_bypassed() as of the last chunk, for the main thread.
	std::atomic<bool> master_bypassed{ false };
	std::atomic<int> pending_count_published{ 0 }; // copy of pending_count for the main thread
	// Events accepted and not yet applied: queued plus pending, without those applied straight
	// from the queue (see takes_pending_slot()). Producers add, the audio thread subtracts. Keeping it within PENDING_EVENT_CAPACITY means pending_events never overflows.
	std::atomic<int> outstanding_events{ 0 };

	// The pools with notes for update_mono() to look after: mono and legato ones,
	// and those that glide from the last note. Audio thread.
	static const int TRACKED_POOLS = 8;
	Ref<SynthVoicePool> tracked_pools[TRACKED_POOLS];
	int tracked_count = 0;

	std::atomic<double> current_time{ 0.0 };
	// Frames mixed so far, advanced by every _mix call whether or not anything is playing.
	std::atomic<int64_t> mixed_frames{ 0 };
	float sample_rate = 44100.0f;
	bool active = false;
	// Written by abandon() on the main thread with AudioServer::lock() held, so
	// the audio thread may read it.
	bool abandoned = false;

	// Audio thread scratch buffers (see MIX_CHUNK).
	float voice_buffer[MIX_CHUNK];
	float voice_right[MIX_CHUNK]; // The right side of a stereo voice
	float mono_mix[MIX_CHUNK];
	float side_left[MIX_CHUNK]; // Voices away from the centre
	float side_right[MIX_CHUNK];
	bool mixed_sides = false; // The last chunk with a voice wrote them
	float out_left[MIX_CHUNK];
	float out_right[MIX_CHUNK];

	// Master effect chain on the mix (audio thread; installed by events).
	SynthMasterBus master_bus;
	uint32_t master_chain_number = 0; // Of the installed chain

	// The master chains asked for, for resolving parameter names: the one in use
	// and those still to come, by the frame they take effect (guarded by
	// producer_mutex).
	struct QueuedChain {
		int64_t frame = 0;
		uint32_t number = 0;
		Ref<EffectChain> chain;
		Ref<EffectChain> source; // What `chain` is a copy of
		std::vector<std::pair<String, std::shared_ptr<SynthParameterSet>>> sets;
	};
	std::vector<QueuedChain> queued_chains;
	uint32_t chain_numbers = 0;
	// The entry in use on p_frame (< 0: now), or null. With producer_mutex held.
	QueuedChain *chain_on(int64_t p_frame);
	void apply_master_chain(SynthNoteEvent &p_event);

	// The player's (or mixer track's) macro values, null without. The pointer is
	// what the audio thread reads.
	std::shared_ptr<SynthMacroBlock> macro_owner;
	std::atomic<SynthMacroBlock *> macros{ nullptr };
	// Audio thread, with macros: the frame after the last sample a voice put out.
	int64_t sounded_until = 0;
	std::atomic<int64_t> next_voice_id{ 1 }; // For queue_note() and queue_note_at()

	// The level for the game to read, of the output; and the level of the voice
	// mix for SynthLevelModSource. Set as the macro block is.
	SynthMeter meter;
	std::shared_ptr<SynthLevelTap> level_owner;
	std::atomic<SynthLevelTap *> levels{ nullptr };

	// Audio thread.
	SynthTempo tempo;

	// Audio thread.
	SynthParameterRamps parameter_ramps;
	std::atomic<int64_t> ramp_overflows{ 0 };
	bool master_changed = false; // An event touched the master chain: measure its tail

	// Output gains (audio thread only; GAIN_RAMP events). `current` is the
	// gain at the start of the next chunk's first sample.
	struct GainStage {
		float current = 1.0f;
		float start = 1.0f;
		float target = 1.0f;
		int32_t ramp_total = 0; // 0 = no ramp running
		int32_t ramp_pos = 0; // frames of the ramp already played

		float at(int p_offset) const {
			if (ramp_total == 0) {
				return current;
			}
			const int pos = ramp_pos + p_offset;
			return pos >= ramp_total ? target : (float)((double)start + ((double)target - (double)start) * (double)pos / (double)ramp_total);
		}

		void advance(int p_frames) {
			if (ramp_total == 0) {
				return;
			}
			ramp_pos += p_frames;
			if (ramp_pos >= ramp_total) {
				ramp_total = 0;
				current = target;
			} else {
				current = (float)((double)start + ((double)target - (double)start) * (double)ramp_pos / (double)ramp_total);
			}
		}
	};
	GainStage gain_stages[GAIN_STAGES];

	// Rate scale of the voices' pitch: that of the node which plays the synth, times
	// the host's while there is one. Followed over PITCH_GLIDE_SECONDS, in chunks of
	// PITCH_CHUNK frames, and in semitones: at a scale of 1 nothing changes.
	static constexpr double PITCH_GLIDE_SECONDS = 0.02;
	static const int PITCH_CHUNK = 64;
	float pitch_target = 0.0f; // Semitones, audio thread
	// PITCH_RAMP events: a linear ramp of a scale, on top of the rate. Audio thread.
	GainStage pitch_ramp;
	float pitch_ramp_offset = 0.0f; // Semitones, of the block being rendered

	// A host (see synth_speaker.h). While there is one the node's own output is
	// silent and each rendered block is kept for the host to copy, mixed to mono.
	static const int BLOCK_CAPACITY = 512; // The AudioServer's mix step
	std::atomic<bool> hosted{ false };
	std::atomic<float> follower_gain{ 1.0f };
	std::atomic<float> host_rate{ 1.0f };
	std::atomic<uint64_t> driver_number{ 0 }; // 0: the playback itself is mixed
	std::atomic<bool> had_host{ false }; // Sticky: a host that was cleared still fades out
	float own_gain = 1.0f; // Audio thread
	std::atomic<bool> own_silent{ false }; // The last block was faded to the host
	float block_mono[2][BLOCK_CAPACITY]; // By block_serial & 1
	int block_frames = 0;
	uint64_t block_serial = 0;

	void render(AudioFrame *p_buffer, float p_rate_scale, int p_frames);
	void follow(AudioFrame *p_buffer, int p_frames);

	// Audio thread: the time p_frames after current_time.
	double time_after(int p_frames) const;
	int64_t mixed_step = -1; // The last STREAM_STEP frames with a chunk that was not idle
	// Renders one chunk (frames <= MIX_CHUNK) into p_buffer. p_position: the
	// playback frame of its first sample.
	void mix_chunk(AudioFrame *p_buffer, int p_frames, int64_t p_position);

	// Applies headroom, output gains and the limit (in that order) to a chunk,
	// advancing the running ramps.
	void apply_output_stage(AudioFrame *p_buffer, int p_frames, bool p_silent);

	// Audio thread helpers
	// Brings the ramps of single notes to p_position, covered and waiting ones too.
	void follow_note_ramps(int64_t p_position);
	void process_events(int64_t p_block_start);
	void apply_event(SynthNoteEvent &p_event);
	void start_note(const SynthNoteEvent &p_event);
	void apply_pending_until(int64_t p_frame);
	static void clear_event(SynthNoteEvent &p_event);
	void choke_for_new_notes();
	void start_voice(const Ref<SynthVoice> &p_voice, const Ref<SynthNoteContext> &p_context);
	void move_voice_to_end(int p_index);
	void remove_active_voice_at(int p_index);
	void start_voice(const Ref<SynthVoice> &p_voice, const Ref<SynthNoteContext> &p_context, bool p_keep_previous);

	// Mono, legato and glide (synth_mono.cpp). Audio thread.
	bool track_pool(const Ref<SynthVoicePool> &p_pool);
	void wait_for_note(const Ref<SynthVoicePool> &p_pool, const Ref<SynthNoteContext> &p_context, int p_voice);
	void update_mono();
	void update_pool(const Ref<SynthVoicePool> &p_pool);
	void mono_note(const Ref<SynthVoicePool> &p_pool, const Ref<SynthNoteContext> &p_context);
	void mono_return(const Ref<SynthVoicePool> &p_pool, const Ref<SynthNoteContext> &p_context);
	void apply_note_control(const Ref<SynthVoicePool> &p_pool, int p_slot, const SynthNoteContext *p_context, float p_value);
	void release_held();
	void drop_tracked();
	// Audio thread: SILENCE.
	void silence(uint32_t p_serial);

	// A master chain without a frame is installed as it is read from the queue and
	// never waits in pending_events.
	static bool takes_pending_slot(const SynthNoteEvent &p_event) { return p_event.type != SynthNoteEvent::SET_MASTER_CHAIN || p_event.frame >= 0; }
	int get_free_ring_slots() const;
	int get_free_pending_slots() const;

protected:
	static void _bind_methods();

public:
	SynthAudioStreamPlayback();
	~SynthAudioStreamPlayback();

	/**
	 * @brief Leaks every playback that still exists. Call when the extension shuts down.
	 *
	 * The AudioServer can hold a playback that was sounding at quit, and lets go of it only
	 * after the extension's classes are gone. Freeing it then would crash.
	 */
	static void keep_remaining_alive();

	// Whether any playback still exists.
	static bool has_remaining();

	void set_generator(const Ref<AudioStreamGenerator> &p_generator);
	void set_sample_rate(float p_sample_rate);

	// Clock management
	double get_current_time() const;
	int64_t get_mixed_frames() const;
	int64_t get_late_event_count() const;
	// Ramps that found the table full and jumped to their target.
	int64_t get_ramp_overflow_count() const;
	// Notes cut off, or with STEAL_DROP_NEW not played, because every voice was busy.
	int64_t get_stolen_note_count() const;
	// Voices cut off, or notes not played, because of the load limit.
	int64_t get_shed_note_count() const { return shed_notes.load(std::memory_order_relaxed); }
	// The most voices it may sound just now, 0 when the load limit does not act.
	int get_voice_limit() const;
	// False: this playback keeps its voices whatever the load limit says.
	void set_load_shedding(bool p_enabled) { load_shedding.store(p_enabled, std::memory_order_relaxed); }
	int get_pending_event_count() const;
	int64_t get_clipped_sample_count() const;
	// A bad voice sample counts once, a bad master sample once per channel
	// (see AudioSynthPlayer).
	int64_t get_non_finite_sample_count() const;
	float get_sample_rate() const;
	bool is_master_chain_bypassed() const;
	// The master chain's EffectChain::get_echo_gap(). Offline only: the chain
	// belongs to the mixing thread.
	float get_master_echo_gap() const { return master_bus.get_echo_gap(); }

	// Main thread: soft clip and headroom (see SynthConfiguration). Takes
	// effect at the next mixed chunk.
	void set_output_stage(bool p_soft_clip, float p_headroom_db);

	// Main thread, with AudioServer::lock() held, when the player gives this
	// playback up: every note it holds or has queued is dropped (its context
	// reads as finished) and its voices are let go. The master chain rings on.
	void abandon();
	// Main thread, with AudioServer::lock() held, when another playback takes over
	// this player's macro values. abandon() does it too.
	void release_macros();
	// The player has started another one (play() again): this one fades out and
	// leaves the live values of the totals. Its counters stay in them.
	void retire() { retired.store(true, std::memory_order_relaxed); }
	bool is_abandoned() const { return abandoned; }

	// Main thread. p_hosted: a host plays this synth. p_gain: the player's volume,
	// which its own node can no longer apply.
	void set_host_state(bool p_hosted, float p_gain);
	// Main thread: the next SynthDriverPlayback's number; the one before stops.
	uint64_t next_driver();
	// Audio thread (see synth_speaker.h).
	bool render_as_driver(uint64_t p_number, AudioFrame *p_buffer, float p_rate_scale, int p_frames);
	void set_host_rate(float p_rate) { host_rate.store(p_rate, std::memory_order_relaxed); }
	float get_host_rate() const { return host_rate.load(std::memory_order_relaxed); }
	float get_follower_gain() const { return follower_gain.load(std::memory_order_relaxed); }
	// This block, or the one before it (p_serial - 1).
	const float *get_block(uint64_t p_serial) const { return block_mono[p_serial & 1]; }
	bool is_own_silent() const { return own_silent.load(); }
	int get_block_frames() const { return block_frames; }
	uint64_t get_block_serial() const { return block_serial; }

	// The player's tuning, for queue_note() and queue_note_at(). Main thread.
	void set_tuning_slot(const std::shared_ptr<SynthTuningSlot> &p_slot) { tuning_slot = p_slot; }
	float tuned_note(const Ref<SynthConfiguration> &p_config, float p_note) const;

	// Mixes p_frames on the calling thread. Only for a playback that is NOT registered with
	// the AudioServer (one made with SynthAudioStreamPlayback.new()): it calls _mix directly.
	PackedVector2Array render_offline(int p_frames);
	// Only for a playback the AudioServer does not mix: takes the queued events in,
	// as the next mix would, to make room in the queue.
	void take_queued_events() { process_events(mixed_frames.load(std::memory_order_relaxed)); }
	// Test/offline helper: builds a voice and context from p_config (see Context), queues
	// START_VOICE then NOTE_ON (frame -1) and returns the context, or null on failure.
	Ref<SynthNoteContext> queue_note(const Ref<SynthConfiguration> &p_config, float p_note, float p_velocity);
	// Builds a voice/context like queue_note() and queues START_VOICE and NOTE_ON at p_on_frame,
	// then NOTE_OFF at p_off_frame when p_off_frame >= 0. GS-003 builds the player API on the same events.
	Ref<SynthNoteContext> queue_note_at(const Ref<SynthConfiguration> &p_config, float p_note, float p_velocity, int64_t p_on_frame, int64_t p_off_frame = -1);
	// Queues NOTE_OFF (frame -1) for p_context. Returns false if the queue is full or p_context is null.
	bool queue_note_off(const Ref<SynthNoteContext> &p_context);
	// Queues a SET_TEMPO: from p_frame on the tempo is p_bpm, and p_beat is the
	// position there. NaN for p_beat lets the position go on (p_frame < 0: from
	// the next block). Returns false when the queue is full.
	bool queue_tempo(double p_bpm, int64_t p_frame, double p_beat);
	// The event queue_tempo() pushes.
	static SynthNoteEvent tempo_event(double p_bpm, int64_t p_frame, double p_beat);
	// Queues a GAIN_RAMP at p_frame (absolute mixed_frames; < 0 means next block).
	// Returns false when the queue is full.
	bool queue_gain_ramp(float p_gain, int64_t p_frame, int p_ramp_frames, int p_stage = 0);
	// The same for a PITCH_RAMP.
	bool queue_pitch_scale_ramp(float p_scale, int64_t p_frame, int p_ramp_frames);

	// AudioStreamPlayback implementation
	virtual void _start(double p_from_pos = 0.0) override;
	virtual void _stop() override;
	virtual bool _is_playing() const override;
	virtual int _get_loop_count() const;
	virtual double _get_playback_position() const override;
	virtual void _seek(double p_time) override;
	virtual int _mix(AudioFrame *p_buffer, float p_rate_scale, int p_frames) override;

	// Event queue (main thread side). Returns false if the queue is full.
	bool push_event(const SynthNoteEvent &p_event);
	// Queues all of p_events or none of them; the audio thread sees them in one step. A refusal
	// adds p_count to get_late_event_count() unless p_count_refused is false (the caller retries).
	bool push_events(const SynthNoteEvent *p_events, int p_count, bool p_count_refused = true);
	// Events that still fit. p_release: for note-offs, which may also take RELEASE_RESERVE.
	int get_free_event_slots(bool p_release = false) const;

	// For a producer that has to know there is room before it commits to anything (a voice):
	// hold lock_producers(), ask get_free_event_slots(), then push_events_locked() or count_refused().
	std::unique_lock<std::mutex> lock_producers();
	void push_events_locked(const SynthNoteEvent *p_events, int p_count);
	void count_refused(int p_count);

	// Main thread: lets go of what the audio thread is done with.
	void collect();

	// Voice management (main thread side, queued)
	bool add_voice(const Ref<SynthVoice> &p_voice, const Ref<SynthNoteContext> &p_context, int64_t p_frame = -1);
	// Queues a note_off for every voice in the mix (they ring out through their
	// release). Returns false if the queue is full.
	bool release_all_voices(int64_t p_frame = -1);
	// Queues a SILENCE. Returns false if the queue is full.
	bool queue_silence(int64_t p_frame);
	// Main thread: the left and right parameters p_name ("fx<i>.<param>") of the
	// master chain in use on p_frame (< 0: now), or null. A change of chain that
	// is scheduled has to be asked for before what is set on the new one.
	std::shared_ptr<SynthParameterSet> master_parameter_set(const String &p_name, int64_t p_frame = -1);
	// Main thread: in r_source the chain (as given, not its copy; may be null)
	// whose copy is in use now. False before any was asked for.
	bool get_master_source(Ref<EffectChain> &r_source);
	// Takes in what the next mix would start with, on the calling thread: the queued
	// events, and those due on the next frame. Events for later frames go on waiting.
	// For a paused stream, so that a change asked for before a set_parameter() cannot
	// undo it on resume. Only with AudioServer::lock() held, and not once abandoned.
	void apply_due_events();
	// Sets p_targets at once, ending their ramp. Only while the audio thread is not
	// mixing (AudioServer::lock() held).
	void set_parameter_now(const SynthParameterSet &p_targets, float p_value) {
		parameter_ramps.step(p_targets, p_value);
		if (p_targets.pool == 0) {
			master_bus.parameters_moved(sample_rate);
		}
	}

	// Main thread: the macro values this playback advances and its master chain
	// reads. Set before the master chain, and only once per playback.
	void set_macro_block(const std::shared_ptr<SynthMacroBlock> &p_block);

	// Main thread: the voice mix level its level sources read. Set before the
	// master chain, and only once per playback.
	void set_level_tap(const std::shared_ptr<SynthLevelTap> &p_tap);
	// Main thread: whether a level source found no free setting in the tap.
	bool is_level_tap_full() const;

	// Main thread: the output level (see SynthMeter); p_band is 0, 1 or 2.
	void set_meter_enabled(bool p_enabled) { meter.set_enabled(p_enabled); }
	bool is_meter_enabled() const { return meter.is_enabled(); }
	void set_meter_release_ms(float p_ms) { meter.set_release_ms(p_ms); }
	float get_level() const { return meter.get(SynthMeter::LEVEL); }
	float get_peak() const { return meter.get(SynthMeter::PEAK); }
	float get_band_level(int p_band) const;

	// Main thread: queues a change to the master effect chain p_source (a private
	// copy of it; null or empty removes the effects) on p_frame (< 0: at the next
	// block), over p_fade_frames (see SynthMasterBus::change_chain()). One
	// without a frame also replaces the changes still scheduled. Returns false if
	// the queue is full.
	bool set_master_effect_chain(const Ref<EffectChain> &p_source, int64_t p_frame = -1, int64_t p_fade_frames = 0);
	// The same in two steps, for a producer with a queue of its own: the event to
	// push when it is due. It is what parameter names resolve against from
	// p_frame on.
	SynthNoteEvent master_chain_event(const Ref<EffectChain> &p_source, int64_t p_frame, int64_t p_fade_frames);
	int get_active_voice_count() const;

	// The cost of rendering (see SynthLoadMeter), and the voices: 0 once the
	// playback has not rendered for a while, and for offline rendering.
	float get_dsp_load() const { return load_meter.get_load(SynthLoadMeter::now_nsec()); }
	float get_dsp_load_peak() const { return load_meter.get_peak(SynthLoadMeter::now_nsec()); }
	int get_sounding_voice_count() const { return load_meter.is_live(SynthLoadMeter::now_nsec()) ? voices_published.load(std::memory_order_relaxed) : 0; }
};

} // namespace godot

#endif // SYNTH_AUDIO_STREAM_PLAYBACK_H
