#ifndef DRUM_SYNTH_PRESET_H
#define DRUM_SYNTH_PRESET_H

#include "../core/synth_preset.h"
#include "../effects/effect_chain.h"
#include "drum_engine.h"

namespace godot {

class SynthDrumConfigurationPrototype : public ConfigurationPrototype {
	GDCLASS(SynthDrumConfigurationPrototype, ConfigurationPrototype);

protected:
	static void _bind_methods() {}

public:
	SynthDrumEngine::Model model = SynthDrumEngine::MODEL_KICK;
	float values[DRUM_PARAM_COUNT];

	SynthDrumConfigurationPrototype() {
		for (int i = 0; i < DRUM_PARAM_COUNT; i++) {
			values[i] = DRUM_PARAMS[i].def;
		}
	}
};

class SynthDrumPreset : public SynthPreset {
	GDCLASS(SynthDrumPreset, SynthPreset);

protected:
	static void _bind_methods() {}

	static Ref<ConfigurationPrototype> build(SynthDrumEngine::Model p_model, float p_decay, float p_tone, float p_snap, float p_sweep, float p_drive) {
		Ref<SynthDrumConfigurationPrototype> prototype = memnew(SynthDrumConfigurationPrototype);
		prototype->model = p_model;
		prototype->values[DRUM_DECAY] = p_decay;
		prototype->values[DRUM_TONE] = p_tone;
		prototype->values[DRUM_SNAP] = p_snap;
		prototype->values[DRUM_SWEEP] = p_sweep;
		prototype->values[DRUM_DRIVE] = p_drive;
		return prototype;
	}
};

class SynthKickDeepPreset : public SynthDrumPreset {
	GDCLASS(SynthKickDeepPreset, SynthDrumPreset);

protected:
	static void _bind_methods() {}

public:
	virtual Ref<ConfigurationPrototype> get_configuration() override {
		return build(SynthDrumEngine::MODEL_KICK, 0.9f, 0.2f, 0.2f, 0.45f, 0.15f);
	}
};

class SynthKickPunchPreset : public SynthDrumPreset {
	GDCLASS(SynthKickPunchPreset, SynthDrumPreset);

protected:
	static void _bind_methods() {}

public:
	virtual Ref<ConfigurationPrototype> get_configuration() override {
		return build(SynthDrumEngine::MODEL_KICK, 0.4f, 0.55f, 0.6f, 0.7f, 0.45f);
	}
};

class SynthSnareTightPreset : public SynthDrumPreset {
	GDCLASS(SynthSnareTightPreset, SynthDrumPreset);

protected:
	static void _bind_methods() {}

public:
	virtual Ref<ConfigurationPrototype> get_configuration() override {
		return build(SynthDrumEngine::MODEL_SNARE, 0.25f, 0.55f, 0.6f, 0.4f, 0.2f);
	}
};

class SynthClosedHatPreset : public SynthDrumPreset {
	GDCLASS(SynthClosedHatPreset, SynthDrumPreset);

protected:
	static void _bind_methods() {}

public:
	virtual Ref<ConfigurationPrototype> get_configuration() override {
		return build(SynthDrumEngine::MODEL_CLOSED_HAT, 0.08f, 0.55f, 0.25f, 0.0f, 0.0f);
	}
};

class SynthOpenHatPreset : public SynthDrumPreset {
	GDCLASS(SynthOpenHatPreset, SynthDrumPreset);

protected:
	static void _bind_methods() {}

public:
	virtual Ref<ConfigurationPrototype> get_configuration() override {
		return build(SynthDrumEngine::MODEL_OPEN_HAT, 0.6f, 0.5f, 0.25f, 0.0f, 0.0f);
	}
};

class SynthClapPreset : public SynthDrumPreset {
	GDCLASS(SynthClapPreset, SynthDrumPreset);

protected:
	static void _bind_methods() {}

public:
	virtual Ref<ConfigurationPrototype> get_configuration() override {
		return build(SynthDrumEngine::MODEL_CLAP, 0.35f, 0.5f, 0.5f, 0.0f, 0.15f);
	}
};

class SynthTomPreset : public SynthDrumPreset {
	GDCLASS(SynthTomPreset, SynthDrumPreset);

protected:
	static void _bind_methods() {}

public:
	virtual Ref<ConfigurationPrototype> get_configuration() override {
		return build(SynthDrumEngine::MODEL_TOM, 0.5f, 0.4f, 0.25f, 0.5f, 0.1f);
	}
};

class SynthRimshotPreset : public SynthDrumPreset {
	GDCLASS(SynthRimshotPreset, SynthDrumPreset);

protected:
	static void _bind_methods() {}

public:
	virtual Ref<ConfigurationPrototype> get_configuration() override {
		return build(SynthDrumEngine::MODEL_RIMSHOT, 0.08f, 0.5f, 0.4f, 0.0f, 0.5f);
	}
};

class SynthCowbellPreset : public SynthDrumPreset {
	GDCLASS(SynthCowbellPreset, SynthDrumPreset);

protected:
	static void _bind_methods() {}

public:
	virtual Ref<ConfigurationPrototype> get_configuration() override {
		return build(SynthDrumEngine::MODEL_COWBELL, 0.4f, 0.5f, 0.5f, 0.0f, 0.15f);
	}
};

class SynthCymbalPreset : public SynthDrumPreset {
	GDCLASS(SynthCymbalPreset, SynthDrumPreset);

protected:
	static void _bind_methods() {}

public:
	virtual Ref<ConfigurationPrototype> get_configuration() override {
		return build(SynthDrumEngine::MODEL_CYMBAL, 1.8f, 0.5f, 0.3f, 0.0f, 0.0f);
	}
};

} // namespace godot

#endif // DRUM_SYNTH_PRESET_H
