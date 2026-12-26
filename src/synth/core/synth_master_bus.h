#ifndef SYNTH_MASTER_BUS_H
#define SYNTH_MASTER_BUS_H

#include "../effects/effect_chain.h"
#include "synth_note_context.h"
#include <cstdint>

namespace godot {

/**
 * @brief Runs a configuration's master effect chain on the mix of all voices.
 *
 * Plain C++ helper (not a Godot class), shared by SynthAudioStreamPlayback
 * and SynthOfflineRenderer so both use the same code. The chain is a private
 * copy made by prepare_chain() on the main thread; process() runs on the
 * audio thread and doesn't allocate.
 *
 * A change of chain is a crossfade of the inputs: every side of it (the new
 * chain, the ones on their way out, and the dry signal where there is no
 * chain) takes a share of the voice mix, the shares moving linearly and adding
 * up to 1, and their outputs are added. A chain on its way out then rings on
 * with silent input. The fades and ring-outs are counted in frames. A change is
 * made at once only before the first sound, and after the last voice has been
 * gone for longer than GRACE_FRAMES and the tail: a voice in the mix counts
 * however silent it is just now. (How far into silence a tail without any change
 * is followed still depends on the block size, inaudibly.) No chain is ever released here: the Refs stay until a later change
 * hands them back through change_chain().
 */
class SynthMasterBus {
public:
	// The fade of a change that asks for none, so that it cannot click.
	static constexpr float SWITCH_SECONDS = 0.008f;
	// How long a chain on its way out rings at most, once its input is gone. One
	// whose tail is longer (an endless echo) fades out over the last seconds.
	static constexpr float MAX_RING_SECONDS = 12.0f;
	static constexpr float CAP_FADE_SECONDS = 2.0f;

private:
	static constexpr float MIN_RING_SECONDS = 0.05f; // A filter without a tail still rings
	static constexpr float END_FADE_SECONDS = 0.02f;
	static constexpr float KILL_SECONDS = 0.005f; // Of the oldest, to make room
	static constexpr int OUTGOING = 2;
	static constexpr int SEGMENT = 512; // The longest process() takes at once

	// A side's share of the input, moving from `from` to `to` over the fade.
	struct Share {
		float from = 0.0f;
		float to = 0.0f;
	};

	// Audio thread: a chain that ran away, or whose bad blocks keep coming.
	struct Screen {
		bool bypassed = false;
		int bad_frames = 0;
		double clean_seconds = 0.0;
	};

	struct Outgoing {
		Ref<EffectChain> chain; // Kept after it is done, until a change takes it
		bool active = false;
		Share share;
		int64_t left = 0; // Frames until it is silent
		int64_t ring = 0; // Of which after its input is gone
		int64_t end_fade = 1; // The last frames of `left` fade the output out
		int kill_left = 0; // > 0: being faded out to make room
		uint64_t order = 0;
		Screen screen;
	};

	Ref<EffectChain> chain;
	Share share; // Of `chain`
	Share dry; // Of the voice mix as it is
	int64_t fade_pos = 0;
	int64_t fade_total = 0; // 0: every share is at its `to`
	Outgoing outgoing[OUTGOING];
	uint64_t retired = 0;
	int kill_total = 0;
	// A change that waits for a slot to be free (see KILL_SECONDS).
	bool has_waiting = false;
	Ref<EffectChain> waiting;
	float waiting_tail = 0.0f;
	int64_t waiting_fade = 0;
	bool ran = false; // `chain` has processed a frame
	// Frames since the voice mix last had a sample that was not silent, NEVER
	// before the first one.
	static constexpr int64_t NEVER = INT64_MAX / 2;
	int64_t quiet_frames = NEVER;
	bool voices_last = false; // The last block had a voice in the mix
	// Longer than a block of the mix, so that the frame a voice left in does not
	// show: the block it left at depends on how the mix is cut.
	static constexpr int64_t GRACE_FRAMES = 4 * SEGMENT;
	float rate = 44100.0f;
	float scratch_left[1 + OUTGOING][SEGMENT];
	float scratch_right[1 + OUTGOING][SEGMENT];
	// Context the master effects read their modulation from. Its note is
	// held forever (an ADSR sits at sustain, LFOs run on absolute time).
	Ref<SynthNoteContext> context;
	int64_t tail_frames = 0;
	int64_t tail_frames_left = 0;
	double tail_bpm = SynthTempo::DEFAULT_BPM; // Of tail_frames

	static constexpr int BAD_FRAMES_TO_BYPASS = 1536;
	Screen screen; // Of `chain`: left out until flush() or idle(), or it is replaced.

	// p_side_left and p_side_right, both or neither: what the panned voices add.
	int copy_dry(const float *p_mono, float *r_left, float *r_right, int p_frames, const float *p_side_left, const float *p_side_right) const;

	static int64_t to_frames(float p_seconds, float p_rate);
	bool is_changing() const;
	bool is_live() const;
	void count_quiet(const float *p_mono, const float *p_side_left, const float *p_side_right, int p_frames);
	float share_at(const Share &p_share, int64_t p_offset) const;
	void settle_shares(); // `from` becomes what the share is now
	void start_change(Ref<EffectChain> &p_chain, float p_tail_seconds, int64_t p_fade_frames);
	void finish_change(); // Jumps to where the changes asked for lead
	static int screen_block(Screen &r_screen, EffectChain *p_chain, float *r_left, float *r_right, int p_frames, double p_seconds_per_frame, bool &r_dry);
	int process_changing(const float *p_mono, float *r_left, float *r_right, int p_frames, double p_start_time, double p_seconds_per_frame, bool p_voices_playing,
			const float *p_side_left, const float *p_side_right, int p_to_step);
	void count_down(int p_frames, bool p_voices_playing, int p_to_step);

public:
	SynthMasterBus();

	// Main thread: returns a playable stereo copy of p_source for this
	// sample rate (allocates), or null if p_source is null or empty. Writes
	// the chain's tail length in seconds to r_tail_seconds.
	static Ref<EffectChain> prepare_chain(const Ref<EffectChain> &p_source, float p_sample_rate, float &r_tail_seconds);

	// Audio thread: moves to p_chain (from prepare_chain, or null for none) over
	// p_fade_frames, at least SWITCH_SECONDS; at once while nothing sounds. What
	// comes back in p_chain is for the caller to release somewhere other than
	// the audio thread: a chain the bus is done with, or null.
	void change_chain(Ref<EffectChain> &p_chain, float p_tail_seconds, float p_sample_rate, int64_t p_fade_frames = 0);

	bool has_chain() const;

	// Audio thread, before process(): the tempo, for the master effects and
	// what modulates them.
	void follow_tempo(const SynthBeatClock &p_clock);

	// Audio thread: the context the master effects read their modulation from.
	SynthNoteContext *get_context_ptr() const { return context.ptr(); }

	// Audio thread: parameters of the chain were changed. The tail may now be
	// longer, and it is never made shorter.
	void parameters_moved(float p_sample_rate);

	// Audio thread: how long the chains ring after their input, in frames.
	float get_echo_gap() const;
	int64_t get_tail_frames() const;

	// True while there is something to play after the voices stopped: a tail, or
	// a change of chain that has not finished.
	bool is_ringing() const;

	// Audio thread: true if p_frames from now there may be no tail left, so that a
	// tail that is getting longer has to be measured at once. Always for a chain
	// without a tail, whose length costs nothing to ask for.
	bool is_tail_running_out(int p_frames) const {
		return tail_frames == 0 || (tail_frames_left > 0 && tail_frames_left <= p_frames);
	}

	// Audio thread: true while a chain that ran away is left out.
	bool is_bypassed() const { return screen.bypassed; }

	// Audio thread: clears the chain's delay lines and filter states, and takes
	// a left out chain back. A change under way is finished at once.
	void flush();

	// Audio thread: flush(), and nothing is left to ring.
	void silence();

	// Audio thread: p_frames without a voice or a tail to play. A chain that had
	// been left out starts again with the next note.
	void idle(int p_frames);

	// Audio thread: mono voice mix in, stereo out. p_voices_playing restarts
	// the tail countdown, which ends on a STREAM_STEP-th frame of the stream
	// whatever the blocks; p_to_step: the frames from this block's end to the
	// next such frame.
	// NaN/inf output samples become silence; if the chain produced any, it is
	// reset so it cannot stay stuck. NaN or inf between two effects makes the
	// whole block bad. A signal over OutputStage::RUNAWAY_LIMIT anywhere in the
	// chain, or bad blocks that keep coming, resets and bypasses it. Returns how
	// many samples were silenced or discarded, counted per channel.
	int process(const float *p_mono, float *r_left, float *r_right, int p_frames, double p_start_time, double p_seconds_per_frame, bool p_voices_playing,
			const float *p_side_left = nullptr, const float *p_side_right = nullptr, int p_to_step = 0);
};

} // namespace godot

#endif // SYNTH_MASTER_BUS_H
