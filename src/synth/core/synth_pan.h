#ifndef SYNTH_PAN_H
#define SYNTH_PAN_H

#include "synth_target.h"
#include <cmath>
#include <memory>

namespace godot {

/**
 * @brief A voice's place in the stereo field: 0 left, 0.5 centre, 1 right.
 *
 * Applied where the voice is added to the mix. For a voice with two sides of its
 * own it is a balance, with the same gains. Equal power,
 * with the centre at unity gain (so the hard sides are 3 dB louder on their one
 * channel), and a voice in the centre takes no part in it at all.
 */
class SynthPan {
	// Shared with the SynthTargets that write it.
	std::shared_ptr<SynthNoteValue> position = std::make_shared<SynthNoteValue>(CENTRE);
	float left = 1.0f;
	float right = 1.0f;
	float goal = CENTRE; // The position left and right are at, or heading for
	float left_step = 0.0f;
	float right_step = 0.0f;
	int steps = 0;
	bool jump = true; // Nothing is heard: go straight to the position

public:
	// The gains of the two sides at a position.
	static void gains(float p_position, float &r_left, float &r_right) {
		if (p_position == CENTRE) {
			r_left = r_right = 1.0f;
			return;
		}
		const float angle = p_position * 1.57079632679489661923f;
		r_left = 1.41421356237309504880f * std::cos(angle);
		r_right = 1.41421356237309504880f * std::sin(angle);
	}

private:
	void aim(float p_sample_rate) {
		const float wanted = position->value;
		if (jump) {
			jump = false;
			goal = wanted;
			gains(wanted, left, right);
			steps = 0;
		} else if (wanted != goal) {
			goal = wanted;
			float to_left = 0.0f;
			float to_right = 0.0f;
			gains(wanted, to_left, to_right);
			const int length = (int)(GLIDE_SECONDS * p_sample_rate);
			steps = length > 0 ? length : 1;
			left_step = (to_left - left) / (float)steps;
			right_step = (to_right - right) / (float)steps;
		}
	}

public:
	static constexpr const char *NAME = "pan";
	static constexpr float CENTRE = 0.5f;
	// A move under a sounding voice takes this long.
	static constexpr float GLIDE_SECONDS = 0.003f;

	// Main thread.
	SynthTarget target() const {
		SynthTarget result;
		result.pan = position;
		result.value = position.get();
		result.lo = 0.0f;
		result.hi = 1.0f;
		result.note_scoped = true;
		return result;
	}

	// Audio thread: a new note drops the last one's own position.
	void note_start(bool p_heard) {
		position->end_note();
		jump = jump || !p_heard;
	}

	// Audio thread: true if the voice goes into the middle as it is, so that
	// mix() is not needed.
	bool is_centred(float p_sample_rate) {
		aim(p_sample_rate);
		return steps == 0 && goal == CENTRE;
	}

	// Audio thread, after is_centred() returned false: adds the voice to the
	// left and right of the panned voices.
	void mix(const float *p_voice, float *r_left, float *r_right, int p_frames) {
		mix_sides(p_voice, p_voice, r_left, r_right, p_frames);
	}
	void mix_sides(const float *p_left, const float *p_right, float *r_left, float *r_right, int p_frames) {
		int i = 0;
		for (; i < p_frames && steps > 0; i++) {
			left += left_step;
			right += right_step;
			if (--steps == 0) {
				gains(goal, left, right);
			}
			r_left[i] += p_left[i] * left;
			r_right[i] += p_right[i] * right;
		}
		for (; i < p_frames; i++) {
			r_left[i] += p_left[i] * left;
			r_right[i] += p_right[i] * right;
		}
	}
};

} // namespace godot

#endif // SYNTH_PAN_H
