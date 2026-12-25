#ifndef SAMPLE_PARAMS_H
#define SAMPLE_PARAMS_H

namespace godot {

// The sample engine's modulated parameters. The order is the index used by
// SynthSampleConfiguration's properties and the engine's parameter cache.
enum SampleParam {
	SAMPLE_PITCH,
	SAMPLE_AMPLITUDE,
	SAMPLE_START,
	SAMPLE_PARAM_COUNT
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
};

} // namespace godot

#endif // SAMPLE_PARAMS_H
