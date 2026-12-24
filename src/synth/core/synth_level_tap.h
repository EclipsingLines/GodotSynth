#ifndef SYNTH_LEVEL_TAP_H
#define SYNTH_LEVEL_TAP_H

#include "synth_meter.h"
#include <atomic>
#include <cstdint>
#include <godot_cpp/classes/ref.hpp>
#include <memory>

namespace godot {

class AudioStreamGeneratorEngine;
class EffectChain;

/**
 * @brief The level of a playback's voice mix, as SynthLevelModSource reads it.
 *
 * Plain C++, shared (std::shared_ptr) by the player, its playback and the level
 * sources bound to it. The voice mix is measured before the master chain and
 * the output gains. The followers live here and advance on a grid of GRID
 * frames of the playback's clock. A read for frame f gets the value of the last
 * grid step DELAY frames earlier: that one exists however the mix is cut into
 * blocks, because no block is longer than DELAY.
 *
 * A slot is one setting (what, attack, release). Slots are only added, on the
 * main thread, and never given back: a player takes a new tap when its stream
 * starts over. Nothing here allocates, locks or frees on the audio thread.
 */
class SynthLevelTap {
public:
	static const int CAPACITY = 32;
	static const int GRID = 32;
	static const int DELAY = 512; // SynthAudioStreamPlayback::MIX_CHUNK
	static const int RING = 64;

	// Main thread: the slot with these settings (SynthMeter::Value), or -1 when full.
	int add(int p_what, float p_attack_ms, float p_release_ms);
	// Main thread: add() has returned -1.
	bool has_refused() const { return refused; }

	// Audio thread (or a render that nothing else reads).
	bool is_empty() const { return count.load(std::memory_order_acquire) == 0; }
	// p_count frames from p_position on: the mix of the centred voices and what
	// the panned ones add to each side. Any of the three may be null (silence).
	void feed(const float *p_mono, const float *p_side_left, const float *p_side_right, int p_count, int64_t p_position, float p_sample_rate);
	float read(int p_slot, int64_t p_frame) const;

private:
	struct Slot {
		// Set before `count` says the slot exists.
		int what = 0;
		float attack_ms = 0.0f;
		float release_ms = 0.0f;
		// Audio thread
		float attack = 0.0f; // Per grid step; 0 at `rate` 0 means not worked out
		float release = 0.0f;
		float rate = 0.0f;
		float envelope = 0.0f;
		float values[RING] = {};
	};

	Slot slots[CAPACITY];
	std::atomic<int> count{ 0 };
	bool refused = false; // Main thread

	// Audio thread
	SynthBandSplit bands;
	float rate = 0.0f;
	float smoothing = 0.0f; // Of the mean squares, per sample
	int64_t next_position = -1;
	float square_left = 0.0f;
	float square_right = 0.0f;
	float square_band[3] = {};
	float peak = 0.0f;
	int64_t steps[RING] = {}; // Which grid step each entry of the rings holds, plus 1

	void step(int64_t p_step);
};

// Main thread: connects every SynthLevelModSource of the engine and its voice
// effects, or of a chain (with its right channel copies), to p_tap. Only for
// copies made for this player: the binding is kept in the source.
void synth_bind_levels(const Ref<AudioStreamGeneratorEngine> &p_engine, const std::shared_ptr<SynthLevelTap> &p_tap);
void synth_bind_levels(const Ref<EffectChain> &p_chain, const std::shared_ptr<SynthLevelTap> &p_tap);

} // namespace godot

#endif // SYNTH_LEVEL_TAP_H
