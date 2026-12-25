#ifndef SAMPLE_PARAMS_H
#define SAMPLE_PARAMS_H

namespace godot {

// The sample engine's modulated parameters. The order is the index used by
// SynthSampleConfiguration's properties and the engine's parameter cache.
enum SampleParam {
	SAMPLE_PITCH,
	SAMPLE_AMPLITUDE,
	SAMPLE_START,
	// From here on only a granular sound listens. New ones go at the end.
	SAMPLE_SPEED,
	SAMPLE_POSITION,
	SAMPLE_GRAIN_SIZE,
	SAMPLE_OVERLAP,
	SAMPLE_SPRAY,
	SAMPLE_PITCH_SPRAY,
	SAMPLE_GRAIN_SPREAD,
	SAMPLE_PARAM_COUNT,
	SAMPLE_PLAIN_PARAM_COUNT = SAMPLE_SPEED
};

struct SampleParamInfo {
	const char *name;
	float def;
	float min;
	float max;
	const char *hint; // Inspector range.
};

inline constexpr SampleParamInfo SAMPLE_PARAMS[SAMPLE_PARAM_COUNT] = {
	{ "pitch", 0.0f, -48.0f, 48.0f, "-24,24,0.01,or_less,or_greater" }, // Semitones added to the note.
	{ "amplitude", 1.0f, 0.0f, 1.0f, "0,1,0.01" },
	{ "start", 0.0f, 0.0f, 1.0f, "0,1,0.001" }, // Where in the file a note begins.
	{ "speed", 1.0f, -4.0f, 4.0f, "-4,4,0.01" }, // Of the playhead: 1 as recorded, 0 frozen.
	{ "position", 0.0f, -1.0f, 1.0f, "-1,1,0.001" }, // Added to the playhead, in files.
	{ "grain_size", 0.08f, 0.005f, 1.0f, "0.005,1,0.001,suffix:s" },
	{ "overlap", 4.0f, 1.0f, 8.0f, "1,8,0.01" },
	{ "spray", 0.0f, 0.0f, 1.0f, "0,1,0.001,suffix:s" },
	{ "pitch_spray", 0.0f, 0.0f, 24.0f, "0,24,0.01,suffix:semitones" },
	{ "grain_spread", 0.0f, 0.0f, 1.0f, "0,1,0.01" },
};

} // namespace godot

#endif // SAMPLE_PARAMS_H
