#ifndef RESONATOR_PARAMS_H
#define RESONATOR_PARAMS_H

namespace godot {

// The resonator engine's modulated parameters. The order is the index used by
// ResonatorSynthConfiguration's properties and the engine's parameter cache.
enum ResonatorParam {
	RESONATOR_PITCH,
	RESONATOR_AMPLITUDE,
	RESONATOR_DECAY,
	RESONATOR_DAMPING,
	RESONATOR_RELEASE,
	RESONATOR_BRIGHTNESS,
	RESONATOR_NOISE,
	RESONATOR_PICK_POSITION,
	RESONATOR_STIFFNESS,
	RESONATOR_MATERIAL,
	RESONATOR_STRIKE_POSITION,
	RESONATOR_PARAM_COUNT
};

struct ResonatorParamInfo {
	const char *name;
	float def;
	float min;
	float max;
	const char *hint; // Inspector range.
};

inline constexpr ResonatorParamInfo RESONATOR_PARAMS[RESONATOR_PARAM_COUNT] = {
	{ "pitch", 0.0f, -24.0f, 24.0f, "-24,24,0.01" }, // Semitones added to the note.
	{ "amplitude", 1.0f, 0.0f, 1.0f, "0,1,0.01" },
	{ "decay", 3.0f, 0.01f, 30.0f, "0.01,30,0.01,exp,suffix:s" }, // T60 while held.
	{ "damping", 0.3f, 0.0f, 1.0f, "0,1,0.01" }, // Extra loss of the upper partials.
	{ "release", 0.15f, 0.005f, 2.0f, "0.005,2,0.001,exp,suffix:s" }, // T60 after note-off.
	{ "brightness", 0.6f, 0.0f, 1.0f, "0,1,0.01" }, // Exciter hardness at full velocity.
	{ "noise", 0.5f, 0.0f, 1.0f, "0,1,0.01" }, // Exciter: 0 smooth pulse, 1 noise burst.
	{ "pick_position", 0.2f, 0.0f, 0.5f, "0,0.5,0.01" }, // String mode; 0 turns the comb off.
	{ "stiffness", 0.0f, 0.0f, 1.0f, "0,1,0.01" }, // String mode.
	{ "material", 0.0f, 0.0f, 5.0f, "0,5,0.01" }, // Modal mode, see resonator_materials.h.
	{ "strike_position", 0.3f, 0.0f, 1.0f, "0,1,0.01" }, // Modal mode: 0 edge, 1 centre.
};

} // namespace godot

#endif // RESONATOR_PARAMS_H
