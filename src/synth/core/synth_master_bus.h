#ifndef SYNTH_MASTER_BUS_H
#define SYNTH_MASTER_BUS_H

#include "../effects/effect_chain.h"
#include "synth_note_context.h"

namespace godot {

/**
 * @brief Runs a configuration's master effect chain on the mix of all voices.
 *
 * Plain C++ helper (not a Godot class), shared by SynthAudioStreamPlayback
 * and SynthOfflineRenderer so both use the same code. The chain is a private
 * copy made by prepare_chain() on the main thread; process() runs on the
 * audio thread and doesn't allocate.
 */
class SynthMasterBus {
	Ref<EffectChain> chain;
	// Context the master effects read their modulation from. Its note is
	// held forever (an ADSR sits at sustain, LFOs run on absolute time).
	Ref<SynthNoteContext> context;
	int64_t tail_frames = 0;
	int64_t tail_frames_left = 0;
	double tail_bpm = SynthTempo::DEFAULT_BPM; // Of tail_frames

	// Audio thread: a chain that ran away is left out, the voices passing
	// through dry, until flush() or idle(), or the chain is replaced. Bad
	// blocks add up as they do for a voice (SynthVoice::screen).
	static constexpr int BAD_FRAMES_TO_BYPASS = 1536;
	bool bypassed = false;
	int bad_frames = 0;
	double clean_seconds = 0.0;

	// p_side_left and p_side_right, both or neither: what the panned voices add.
	int copy_dry(const float *p_mono, float *r_left, float *r_right, int p_frames, const float *p_side_left, const float *p_side_right) const;

public:
	SynthMasterBus();

	// Main thread: returns a playable stereo copy of p_source for this
	// sample rate (allocates), or null if p_source is null or empty. Writes
	// the chain's tail length in seconds to r_tail_seconds.
	static Ref<EffectChain> prepare_chain(const Ref<EffectChain> &p_source, float p_sample_rate, float &r_tail_seconds);

	// Audio thread: installs p_chain (from prepare_chain) and hands the
	// previous chain back through p_chain, so the caller can release it
	// somewhere other than the audio thread.
	void swap_chain(Ref<EffectChain> &p_chain, float p_tail_seconds, float p_sample_rate);

	bool has_chain() const;

	// Audio thread, before process(): the tempo, for the master effects and
	// what modulates them.
	void follow_tempo(const SynthBeatClock &p_clock);

	// Audio thread: the context the master effects read their modulation from.
	SynthNoteContext *get_context_ptr() const { return context.ptr(); }

	// Audio thread: parameters of the chain were changed. The tail may now be
	// longer, and it is never made shorter.
	void parameters_moved(float p_sample_rate);

	// Audio thread: how long the chain rings after its input, in frames.
	float get_echo_gap() const { return chain.is_valid() && !bypassed ? chain->get_echo_gap() : 0.0f; }
	int64_t get_tail_frames() const { return chain.is_valid() && !bypassed ? tail_frames : 0; }

	// True while the chain still has a tail to play after the voices stopped.
	bool is_ringing() const;

	// Audio thread: true if p_frames from now there may be no tail left, so that a
	// tail that is getting longer has to be measured at once. Always for a chain
	// without a tail, whose length costs nothing to ask for.
	bool is_tail_running_out(int p_frames) const {
		return tail_frames == 0 || (tail_frames_left > 0 && tail_frames_left <= p_frames);
	}

	// Audio thread: true while a chain that ran away is left out.
	bool is_bypassed() const { return bypassed; }

	// Audio thread: clears the chain's delay lines and filter states, and takes
	// a left out chain back.
	void flush();

	// Audio thread: flush(), and nothing is left to ring.
	void silence();

	// Audio thread: no voice is playing and no tail is left. A chain that had
	// been left out starts again with the next note.
	void idle();

	// Audio thread: mono voice mix in, stereo out. p_voices_playing restarts
	// the tail countdown.
	// NaN/inf output samples become silence; if the chain produced any, it is
	// reset so it cannot stay stuck. NaN or inf between two effects makes the
	// whole block bad. A signal over OutputStage::RUNAWAY_LIMIT anywhere in the
	// chain, or bad blocks that keep coming, resets and bypasses it. Returns how
	// many samples were silenced or discarded, counted per channel.
	int process(const float *p_mono, float *r_left, float *r_right, int p_frames, double p_start_time, double p_seconds_per_frame, bool p_voices_playing,
			const float *p_side_left = nullptr, const float *p_side_right = nullptr);
};

} // namespace godot

#endif // SYNTH_MASTER_BUS_H
