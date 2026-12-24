#ifndef DRUM_PARAMS_H
#define DRUM_PARAMS_H

namespace godot {

// The drum engine's modulated parameters. The order is the index used by
// SynthDrumConfiguration's properties and the engine's parameter cache.
enum DrumParam {
	DRUM_PITCH,
	DRUM_AMPLITUDE,
	DRUM_DECAY,
	DRUM_TONE,
	DRUM_SNAP,
	DRUM_SWEEP,
	DRUM_DRIVE,
	DRUM_PARAM_COUNT
};

struct DrumParamInfo {
	const char *name;
	float def;
	float min;
	float max;
	const char *hint; // Inspector range.
};

inline constexpr DrumParamInfo DRUM_PARAMS[DRUM_PARAM_COUNT] = {
	{ "pitch", 0.0f, -24.0f, 24.0f, "-24,24,0.01" }, // Semitones added to the note.
	{ "amplitude", 1.0f, 0.0f, 1.0f, "0,1,0.01" },
	// Time to fall by 60 dB. The longest hit (1.5 times this) must end before
	// a released voice's ring-out limits in SynthVoice.
	{ "decay", 0.4f, 0.005f, 6.0f, "0.005,6,0.001,exp,suffix:s" },
	{ "tone", 0.5f, 0.0f, 1.0f, "0,1,0.01" },
	{ "snap", 0.5f, 0.0f, 1.0f, "0,1,0.01" },
	{ "sweep", 0.5f, 0.0f, 1.0f, "0,1,0.01" },
	{ "drive", 0.0f, 0.0f, 1.0f, "0,1,0.01" },
};

} // namespace godot

#endif // DRUM_PARAMS_H
