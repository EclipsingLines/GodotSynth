#ifndef DRUM_SYNTH_CONFIGURATION_H
#define DRUM_SYNTH_CONFIGURATION_H

#include "../core/modulated_parameter.h"
#include "../core/synth_configuration.h"
#include "drum_engine.h"

namespace godot {

class SynthDrumPreset;

// A sound for the drum engine. Every parameter has a base value property
// ("decay") and a ModulatedParameter property ("decay_modulation"). A parameter
// that was never set has the default of drum_params.h.
class SynthDrumConfiguration : public SynthConfiguration {
	GDCLASS(SynthDrumConfiguration, SynthConfiguration);

private:
	SynthDrumEngine::Model model = SynthDrumEngine::MODEL_KICK;

	// A parameter with its range, ready for use.
	static Ref<ModulatedParameter> make_parameter(int p_index, float p_value);

protected:
	static void _bind_methods();

public:
	bool uses_tuning() const override { return false; }
	SynthDrumConfiguration();
	virtual ~SynthDrumConfiguration();

	virtual Ref<AudioStreamGeneratorEngine> create_engine() const override;

	void set_model(SynthDrumEngine::Model p_model);
	SynthDrumEngine::Model get_model() const { return model; }

	void set_base_value(int p_index, float p_value);
	float get_base_value(int p_index) const;
	void set_modulation(int p_index, const Ref<ModulatedParameter> &p_param);
	Ref<ModulatedParameter> get_modulation(int p_index) const;

	// Wrappers, so this class binds the voice effect chain under its own name.
	void set_voice_effect_chain(const Ref<EffectChain> &p_chain) { set_effect_chain(p_chain); }
	Ref<EffectChain> get_voice_effect_chain() const { return get_effect_chain(); }

	// Applies a preset's sound. The preset itself is not kept or saved.
	void set_preset(const Ref<SynthDrumPreset> &p_preset);
	Ref<SynthDrumPreset> get_preset() const;
};

} // namespace godot

#endif // DRUM_SYNTH_CONFIGURATION_H
