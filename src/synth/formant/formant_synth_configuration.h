#ifndef FORMANT_SYNTH_CONFIGURATION_H
#define FORMANT_SYNTH_CONFIGURATION_H

#include "../core/modulated_parameter.h"
#include "../core/synth_configuration.h"
#include "formant_engine.h"

namespace godot {

class SynthFormantPreset;

// A sound for the formant engine. Every parameter has a base value property
// ("vowel") and a ModulatedParameter property ("vowel_modulation"). A new one
// has an envelope on the amplitude, the others have the defaults of
// formant_params.h.
class SynthFormantConfiguration : public SynthConfiguration {
	GDCLASS(SynthFormantConfiguration, SynthConfiguration);

private:
	int singers = 1;

	// A parameter with its range, ready for use.
	static Ref<ModulatedParameter> make_parameter(int p_index, float p_value);
	// The amplitude parameter whose value is that of an envelope.
	static Ref<ModulatedParameter> make_enveloped(const Ref<ModulationSource> &p_source);

protected:
	static void _bind_methods();

public:
	SynthFormantConfiguration();
	virtual ~SynthFormantConfiguration();

	virtual Ref<AudioStreamGeneratorEngine> create_engine() const override;

	void set_singers(int p_count);
	int get_singers() const { return singers; }

	void set_base_value(int p_index, float p_value);
	float get_base_value(int p_index) const;
	void set_modulation(int p_index, const Ref<ModulatedParameter> &p_param);
	Ref<ModulatedParameter> get_modulation(int p_index) const;

	// Wrappers, so this class binds the voice effect chain under its own name.
	void set_voice_effect_chain(const Ref<EffectChain> &p_chain) { set_effect_chain(p_chain); }
	Ref<EffectChain> get_voice_effect_chain() const { return get_effect_chain(); }

	// Applies a preset's sound. The preset itself is not kept or saved.
	void set_preset(const Ref<SynthFormantPreset> &p_preset);
	Ref<SynthFormantPreset> get_preset() const;
};

} // namespace godot

#endif // FORMANT_SYNTH_CONFIGURATION_H
