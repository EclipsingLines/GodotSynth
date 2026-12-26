#ifndef FORMANT_PARAMS_H
#define FORMANT_PARAMS_H

namespace godot {

// The formant engine's modulated parameters. The order is the index used by
// SynthFormantConfiguration's properties and the engine's parameter cache.
enum FormantParam {
	FORMANT_PITCH,
	FORMANT_AMPLITUDE,
	FORMANT_VOWEL,
	FORMANT_SIZE,
	FORMANT_TENSION,
	FORMANT_BREATH,
	FORMANT_GROWL,
	FORMANT_VIBRATO,
	FORMANT_MOUTH,
	FORMANT_NASAL,
	FORMANT_HISS,
	FORMANT_HISS_TONE,
	FORMANT_PARAM_COUNT
};

struct FormantParamInfo {
	const char *name;
	float def;
	float min;
	float max;
	const char *hint; // Inspector range.
};

inline constexpr FormantParamInfo FORMANT_PARAMS[FORMANT_PARAM_COUNT] = {
	{ "pitch", 0.0f, -48.0f, 48.0f, "-24,24,0.01,or_less,or_greater" }, // Semitones added to the note.
	{ "amplitude", 1.0f, 0.0f, 1.0f, "0,1,0.01" },
	{ "vowel", 0.0f, 0.0f, 4.0f, "0,4,0.01" }, // a, e, i, o, u.
	{ "size", 1.0f, 0.4f, 2.5f, "0.4,2.5,0.01,exp" }, // Throat length, 1 = adult.
	{ "tension", 0.5f, 0.0f, 1.0f, "0,1,0.01" },
	{ "breath", 0.1f, 0.0f, 1.0f, "0,1,0.01" },
	{ "growl", 0.0f, 0.0f, 1.0f, "0,1,0.01" },
	{ "vibrato", 0.15f, 0.0f, 2.0f, "0,2,0.01,suffix:semitones" },
	{ "mouth", 1.0f, 0.0f, 1.0f, "0,1,0.01" }, // 0 = closed lips.
	{ "nasal", 0.0f, 0.0f, 1.0f, "0,1,0.01" }, // The nose: with the mouth closed, a hum.
	{ "hiss", 0.0f, 0.0f, 1.0f, "0,1,0.01" }, // Noise at the teeth.
	{ "hiss_tone", 0.5f, 0.0f, 1.0f, "0,1,0.01" }, // 0 "f", 0.5 "sh", 1 "s".
};

} // namespace godot

#endif // FORMANT_PARAMS_H
