#ifndef SYNTH_PARAMETER_RAMPS_H
#define SYNTH_PARAMETER_RAMPS_H

#include "synth_target.h"
#include <cstdint>
#include <memory>
#include <vector>

namespace godot {

// What one scheduled change moves together: the copy of each voice of a pool
// (by voice index, null where a voice has none), or the left and right copies of a
// master effect's parameter. Built on the main thread and never changed after that.
struct SynthParameterSet {
	std::vector<SynthTarget> parameters;
	uint64_t pool = 0; // SynthVoicePool::get_id(); 0 for the master chain
	uint32_t chain = 0; // Master only: the number of the chain it belongs to
	bool geometric = false; // Ramps move in equal ratios (a cutoff in Hz)

	// Two sets with the same first parameter are the same target ("fx0.x", "fx00.x").
	const SynthNoteValue *key() const {
		for (const SynthTarget &parameter : parameters) {
			if (parameter.is_valid()) {
				return parameter.value;
			}
		}
		return nullptr;
	}
};

/**
 * @brief The parameter ramps a playback is running. Audio thread; allocates nothing.
 *
 * update() writes the ramps' values for the block that starts at a frame. The values
 * change only on a grid of BLOCK frames, counted from the frame on which the first
 * ramp of an empty table started, and at a ramp's end, where they are the target
 * exactly. So they depend on the events alone, not on how the mix is cut into blocks.
 *
 * The table holds references to sets that its owner keeps alive elsewhere, so that
 * nothing is freed here.
 */
class SynthParameterRamps {
public:
	static constexpr int CAPACITY = 64;
	static constexpr int BLOCK = 16;
	// How often the length of a tail that a ramp may move is measured, on the same grid.
	static constexpr int TAIL_FRAMES = 512;
	static_assert(TAIL_FRAMES % BLOCK == 0, "Tail points must be grid points.");
	// Parameters of one set that a ramp moves (the largest polyphony).
	static constexpr int MAX_PARAMETERS = 32;

	bool is_empty() const { return count == 0; }

	// Ramps the set from the values it has on p_frame to p_value over p_length
	// frames, instead of any ramp it has. p_length <= 0 is a step. False when the
	// table is full: the set has then jumped to p_value.
	bool start(const std::shared_ptr<SynthParameterSet> &p_set, float p_value, int64_t p_frame, int64_t p_length);
	// Ends the set's ramp, if any, and sets every parameter to p_value.
	void step(const SynthParameterSet &p_set, float p_value);
	// Ends the set's ramp, if any, leaving the values.
	void cancel(const SynthParameterSet &p_set);
	// What a block does to master parameters.
	enum Master {
		MASTER_STILL, ///< No ramp of the master chain.
		MASTER_MOVING, ///< A ramp of the master chain is under way.
		MASTER_ENDED, ///< One reached its target.
	};
	// Writes the values for the block starting at p_position and drops the ramps
	// that have ended.
	Master update(int64_t p_position);
	bool is_tail_point(int64_t p_position) const { return (p_position - origin) % TAIL_FRAMES == 0; }
	// The most frames that can be mixed from p_position before values change.
	int64_t frames_until_change(int64_t p_position) const;
	// A note starts on voice p_voice of a pool: it follows that pool's ramps again.
	void note_started(uint64_t p_pool, int p_voice);
	// A note's own control set p_value for good: ramps leave it alone until the
	// next note on that voice, or the next change for all voices. (A value that
	// ends with its note needs no such care: ramps write under it.)
	void note_control(uint64_t p_pool, const SynthNoteValue *p_value);
	// Every ramp jumps to its target.
	void finish_all();
	// Forgets the master chain's ramps: that chain is gone.
	void drop_master();

private:
	struct Ramp {
		std::shared_ptr<SynthParameterSet> set;
		float from[MAX_PARAMETERS] = {};
		float shared_from[MAX_PARAMETERS] = {}; // Where a note that starts during the ramp joins it
		float to = 0.0f;
		int64_t start = 0;
		int64_t length = 0;
		uint32_t excluded = 0; // Bit i: parameter i has a note's own value
	};

	Ramp ramps[CAPACITY];
	int count = 0;
	int64_t origin = 0; // Of the grid

	int find(const SynthParameterSet &p_set) const;
	void remove(int p_index);
	static float value_at(const Ramp &p_ramp, float p_from, int64_t p_frame);
	static int size_of(const Ramp &p_ramp);
	static void finish(const Ramp &p_ramp);
};

} // namespace godot

#endif // SYNTH_PARAMETER_RAMPS_H
