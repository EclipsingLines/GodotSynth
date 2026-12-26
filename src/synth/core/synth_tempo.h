#ifndef SYNTH_TEMPO_H
#define SYNTH_TEMPO_H

#include <cmath>
#include <cstdint>

namespace godot {

// The tempo of a stream. The position is counted in beats (quarter notes) from
// an anchor: at anchor_frame it is anchor_beat.
struct SynthTempo {
	static constexpr double DEFAULT_BPM = 120.0;
	static constexpr double MIN_BPM = 1.0;
	static constexpr double MAX_BPM = 1000.0;

	double bpm = DEFAULT_BPM;
	int64_t anchor_frame = 0;
	double anchor_beat = 0.0;

	static bool is_valid(double p_bpm) {
		return p_bpm >= MIN_BPM && p_bpm <= MAX_BPM; // Also false for NaN
	}
};

// The tempo as a note context sees it: the context's time `time` is frame
// `frame` of the stream. Positions are worked out from whole frames, so that
// they do not depend on how the mix is cut into blocks.
struct SynthBeatClock {
	SynthTempo tempo;
	double time = 0.0;
	int64_t frame = 0;
	double rate = 44100.0;
	// Of a mix, which counts `frame` from its start and ends a block on every
	// SynthNoteContext::STREAM_STEP-th one. Not so for a block from a script.
	bool stream = false;

	double beat_at(double p_time) const {
		const int64_t frames = frame + (int64_t)std::llround((p_time - time) * rate) - tempo.anchor_frame;
		return tempo.anchor_beat + (double)frames * tempo.bpm / (60.0 * rate);
	}
};

} // namespace godot

#endif // SYNTH_TEMPO_H
