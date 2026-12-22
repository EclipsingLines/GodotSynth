#ifndef RESONATOR_SYNTH_CONFIGURATION_H
#define RESONATOR_SYNTH_CONFIGURATION_H

#include "../core/modulated_parameter.h"
#include "../core/synth_configuration.h"
#include "resonator_engine.h"

namespace godot {

class ResonatorSynthPreset;

// A sound for the resonator engine. Every parameter has a base value property
// ("decay") and a ModulatedParameter property ("decay_modulation"). A parameter
// that was never set keeps the default of resonator_params.h.
class ResonatorSynthConfiguration : public SynthConfiguration {
	GDCLASS(ResonatorSynthConfiguration, SynthConfiguration);

private:
	ResonatorEngine::Mode mode = ResonatorEngine::MODE_STRING;

	// A parameter with its range, ready for use.
	static Ref<ModulatedParameter> make_parameter(int p_index, float p_value);

protected:
	static void _bind_methods();

public:
	ResonatorSynthConfiguration();
	virtual ~ResonatorSynthConfiguration();

	virtual Ref<AudioStreamGeneratorEngine> create_engine() const override;

	void set_mode(ResonatorEngine::Mode p_mode) { mode = p_mode; }
	ResonatorEngine::Mode get_mode() const { return mode; }

	void set_base_value(int p_index, float p_value);
	float get_base_value(int p_index) const;
	void set_modulation(int p_index, const Ref<ModulatedParameter> &p_param);
	Ref<ModulatedParameter> get_modulation(int p_index) const;

	// Wrappers, so this class binds the voice effect chain under its own name.
	void set_voice_effect_chain(const Ref<EffectChain> &p_chain) { set_effect_chain(p_chain); }
	Ref<EffectChain> get_voice_effect_chain() const { return get_effect_chain(); }

	// Applies a preset's sound. The preset itself is not kept or saved.
	void set_preset(const Ref<ResonatorSynthPreset> &p_preset);
	Ref<ResonatorSynthPreset> get_preset() const;
};

} // namespace godot

#endif // RESONATOR_SYNTH_CONFIGURATION_H
