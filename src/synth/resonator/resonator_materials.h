#ifndef RESONATOR_MATERIALS_H
#define RESONATOR_MATERIALS_H

namespace godot {

// Mode tables of the modal resonator. `material` 0..5 picks a row and
// interpolates between neighbouring rows.
//
// Frequency ratios (to the note's pitch) and where they come from:
//   0 wood bar:  tuned marimba bar, first three modes 1 : 4 : 10 (Fletcher &
//                Rossing, "The Physics of Musical Instruments", 2nd ed., ch. 19).
//                Higher modes are extrapolated with the (2n+1)^2 spacing of a bar.
//   1 metal bar: uniform free-free bar, Euler-Bernoulli beam theory, (beta_n L)^2
//                over (beta_1 L)^2 with beta L = 4.7300, 7.8532, 10.9956, ...
//                (Fletcher & Rossing, ch. 2).
//   2 glass:     wine glass, 1 : 2.32 : 4.25 : 6.63 : 9.38 as listed in the Csound
//                manual's "Modal Frequency Ratios" appendix. Higher modes are
//                extrapolated from the growing spacing.
//   3 bell:      church bell partials relative to the prime: hum, prime, tierce,
//                quint, nominal, deciem, undeciem, duodeciem, upper octave
//                (Fletcher & Rossing, ch. 21). The last one is extrapolated.
//   4 membrane:  ideal circular membrane, ratios of Bessel function zeros
//                (Rayleigh, "The Theory of Sound"; Fletcher & Rossing, ch. 3).
//                A simplification: a real centre strike leaves only the ring
//                modes (1, 2.296, 3.6), but `strike_position` weights every row
//                like a bar, which keeps 2.136 and 2.653 as well.
//   5 tube:      air column of a tube closed at one end, odd harmonics
//                (Fletcher & Rossing, ch. 8).
// The decay factors and gains are not measurements. They follow rules of thumb
// (soft materials lose their upper modes quickly) and have not been tuned by ear.
inline constexpr int RESONATOR_MODES = 10;
inline constexpr int RESONATOR_MATERIALS = 6;

struct ResonatorMaterial {
	float ratio[RESONATOR_MODES];
	float decay[RESONATOR_MODES]; // T60 relative to the `decay` parameter.
	float gain[RESONATOR_MODES];
};

inline constexpr ResonatorMaterial RESONATOR_MATERIAL_TABLE[RESONATOR_MATERIALS] = {
	{ // Wood bar
			{ 1.0f, 4.0f, 10.0f, 16.5f, 24.6f, 34.4f, 45.8f, 58.9f, 73.6f, 89.9f },
			{ 1.0f, 0.22f, 0.09f, 0.06f, 0.045f, 0.035f, 0.03f, 0.025f, 0.02f, 0.018f },
			{ 1.0f, 0.45f, 0.22f, 0.11f, 0.07f, 0.05f, 0.04f, 0.03f, 0.02f, 0.015f } },
	{ // Metal bar
			{ 1.0f, 2.756f, 5.404f, 8.933f, 13.344f, 18.638f, 24.814f, 31.872f, 39.812f, 48.635f },
			{ 1.0f, 0.8f, 0.65f, 0.5f, 0.4f, 0.32f, 0.26f, 0.21f, 0.17f, 0.14f },
			{ 1.0f, 0.7f, 0.55f, 0.42f, 0.32f, 0.24f, 0.18f, 0.14f, 0.1f, 0.08f } },
	{ // Glass
			{ 1.0f, 2.32f, 4.25f, 6.63f, 9.38f, 12.6f, 16.3f, 20.5f, 25.1f, 30.2f },
			{ 1.0f, 0.65f, 0.45f, 0.32f, 0.23f, 0.17f, 0.13f, 0.1f, 0.08f, 0.06f },
			{ 1.0f, 0.55f, 0.4f, 0.28f, 0.2f, 0.14f, 0.1f, 0.07f, 0.05f, 0.04f } },
	{ // Bell (mode 1, the prime, is the note)
			{ 0.5f, 1.0f, 1.2f, 1.5f, 2.0f, 2.5f, 2.667f, 3.0f, 4.0f, 5.333f },
			{ 1.6f, 1.0f, 0.85f, 0.6f, 0.7f, 0.45f, 0.4f, 0.35f, 0.25f, 0.18f },
			{ 0.55f, 0.9f, 0.7f, 0.35f, 1.0f, 0.4f, 0.3f, 0.35f, 0.25f, 0.15f } },
	{ // Membrane
			{ 1.0f, 1.594f, 2.136f, 2.296f, 2.653f, 2.918f, 3.156f, 3.501f, 3.6f, 3.652f },
			{ 1.0f, 0.6f, 0.45f, 0.4f, 0.32f, 0.28f, 0.24f, 0.2f, 0.18f, 0.17f },
			{ 1.0f, 0.75f, 0.55f, 0.45f, 0.35f, 0.3f, 0.25f, 0.2f, 0.17f, 0.15f } },
	{ // Tube
			{ 1.0f, 3.0f, 5.0f, 7.0f, 9.0f, 11.0f, 13.0f, 15.0f, 17.0f, 19.0f },
			{ 1.0f, 0.65f, 0.48f, 0.36f, 0.28f, 0.22f, 0.18f, 0.15f, 0.12f, 0.1f },
			{ 1.0f, 0.5f, 0.3f, 0.2f, 0.14f, 0.1f, 0.075f, 0.055f, 0.04f, 0.03f } },
};

} // namespace godot

#endif // RESONATOR_MATERIALS_H
