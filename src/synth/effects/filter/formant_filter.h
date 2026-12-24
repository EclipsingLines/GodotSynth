#ifndef FORMANT_FILTER_H
#define FORMANT_FILTER_H

#include "filter_effect.h"
#include "filter_math.h"

namespace godot {

// Three parallel band-pass filters at the formants of a vowel. vowel_position
// 0..4 runs from A over E, I and O to U and may be modulated. Cutoff, resonance
// and gain are not used.
class FormantFilter : public FilterEffect {
	GDCLASS(FormantFilter, FilterEffect)

public:
	static const char *PARAM_VOWEL_POSITION;

private:
	// Vowel types
	enum VowelType {
		VOWEL_A,
		VOWEL_E,
		VOWEL_I,
		VOWEL_O,
		VOWEL_U,
		VOWEL_COUNT
	};

	// Three formants per vowel, each a band-pass of peak gain 1.
	filter_math::Svf bands[3];
	// g and k of each band
	filter_math::Glide<6> glide;
	// The vowel position the coefficients were computed from.
	float applied_vowel = 0.0f;

	// Formant frequencies and bandwidths for each vowel
	static const float formant_freqs[VOWEL_COUNT][3];
	static const float formant_bandwidths[VOWEL_COUNT][3];

	// Coefficients for a vowel position and the current sample_rate. No
	// allocation: the audio thread calls it when the position changes.
	void update_coefficients(float vowel_pos);
	// The same from the parameter's base value.
	void update_from_base_value();

protected:
	// A formant filter has no cutoff to follow the keyboard with.
	void _validate_property(PropertyInfo &p_property) const;
	static void _bind_methods();

public:
	FormantFilter();
	~FormantFilter();

	float process_sample(float sample, const Ref<SynthNoteContext> &context) override;
	// A new note takes its coefficients at once instead of gliding to them.
	void note_start() override;
	void reset() override;

	// Recomputes the band coefficients for the new rate (main thread, before playback)
	void set_sample_rate(float p_sample_rate) override;

	// Vowel position parameter accessors
	void set_vowel_position_parameter(const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_vowel_position_parameter() const;
	void set_vowel_position_base_value(float p_value);
	float get_vowel_position_base_value() const;

	Ref<SynthAudioEffect> duplicate() const override;
};

} // namespace godot

#endif // FORMANT_FILTER_H
