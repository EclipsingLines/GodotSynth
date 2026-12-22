#ifndef RESONATOR_SYNTH_PRESET_H
#define RESONATOR_SYNTH_PRESET_H

#include "../core/synth_preset.h"
#include "../effects/effect_chain.h"
#include "resonator_engine.h"

namespace godot {

class ResonatorConfigurationPrototype : public ConfigurationPrototype {
	GDCLASS(ResonatorConfigurationPrototype, ConfigurationPrototype);

protected:
	static void _bind_methods() {}

public:
	ResonatorEngine::Mode mode = ResonatorEngine::MODE_STRING;
	float values[RESONATOR_PARAM_COUNT];

	ResonatorConfigurationPrototype() {
		for (int i = 0; i < RESONATOR_PARAM_COUNT; i++) {
			values[i] = RESONATOR_PARAMS[i].def;
		}
	}
};

class ResonatorSynthPreset : public SynthPreset {
	GDCLASS(ResonatorSynthPreset, SynthPreset);

protected:
	static void _bind_methods() {}

	struct Sound {
		ResonatorEngine::Mode mode;
		float amplitude, decay, damping, release, brightness, noise;
		float pick_position, stiffness; // String.
		float material, strike_position; // Modal.
	};

	static Ref<ConfigurationPrototype> build(const Sound &p_sound) {
		Ref<ResonatorConfigurationPrototype> prototype = memnew(ResonatorConfigurationPrototype);
		prototype->mode = p_sound.mode;
		prototype->values[RESONATOR_AMPLITUDE] = p_sound.amplitude;
		prototype->values[RESONATOR_DECAY] = p_sound.decay;
		prototype->values[RESONATOR_DAMPING] = p_sound.damping;
		prototype->values[RESONATOR_RELEASE] = p_sound.release;
		prototype->values[RESONATOR_BRIGHTNESS] = p_sound.brightness;
		prototype->values[RESONATOR_NOISE] = p_sound.noise;
		prototype->values[RESONATOR_PICK_POSITION] = p_sound.pick_position;
		prototype->values[RESONATOR_STIFFNESS] = p_sound.stiffness;
		prototype->values[RESONATOR_MATERIAL] = p_sound.material;
		prototype->values[RESONATOR_STRIKE_POSITION] = p_sound.strike_position;
		return prototype;
	}
};

class NylonStringPreset : public ResonatorSynthPreset {
	GDCLASS(NylonStringPreset, ResonatorSynthPreset);

protected:
	static void _bind_methods() {}

public:
	virtual Ref<ConfigurationPrototype> get_configuration() override {
		return build({ ResonatorEngine::MODE_STRING, 0.9f, 3.5f, 0.35f, 0.15f, 0.55f, 0.6f, 0.18f, 0.02f, 0.0f, 0.3f });
	}
};

class HarpPreset : public ResonatorSynthPreset {
	GDCLASS(HarpPreset, ResonatorSynthPreset);

protected:
	static void _bind_methods() {}

public:
	virtual Ref<ConfigurationPrototype> get_configuration() override {
		return build({ ResonatorEngine::MODE_STRING, 0.55f, 5.0f, 0.22f, 0.4f, 0.5f, 0.2f, 0.4f, 0.0f, 0.0f, 0.3f });
	}
};

class MarimbaPreset : public ResonatorSynthPreset {
	GDCLASS(MarimbaPreset, ResonatorSynthPreset);

protected:
	static void _bind_methods() {}

public:
	virtual Ref<ConfigurationPrototype> get_configuration() override {
		return build({ ResonatorEngine::MODE_MODAL, 1.0f, 1.4f, 0.15f, 0.25f, 0.45f, 0.1f, 0.2f, 0.0f, 0.0f, 0.55f });
	}
};

class BellPreset : public ResonatorSynthPreset {
	GDCLASS(BellPreset, ResonatorSynthPreset);

protected:
	static void _bind_methods() {}

public:
	virtual Ref<ConfigurationPrototype> get_configuration() override {
		return build({ ResonatorEngine::MODE_MODAL, 0.85f, 8.0f, 0.1f, 1.5f, 0.75f, 0.1f, 0.2f, 0.0f, 3.0f, 0.2f });
	}
};

class GlassPreset : public ResonatorSynthPreset {
	GDCLASS(GlassPreset, ResonatorSynthPreset);

protected:
	static void _bind_methods() {}

public:
	virtual Ref<ConfigurationPrototype> get_configuration() override {
		return build({ ResonatorEngine::MODE_MODAL, 1.0f, 3.0f, 0.15f, 0.8f, 0.7f, 0.15f, 0.2f, 0.0f, 2.0f, 0.25f });
	}
};

} // namespace godot

#endif // RESONATOR_SYNTH_PRESET_H
