#ifndef FORMANT_SYNTH_PRESET_H
#define FORMANT_SYNTH_PRESET_H

#include "../core/synth_preset.h"
#include "../effects/effect_chain.h"
#include "../mod/adsr/adsr.h"
#include "../mod/lfo/lfo.h"
#include "formant_params.h"

namespace godot {

class SynthFormantConfigurationPrototype : public ConfigurationPrototype {
	GDCLASS(SynthFormantConfigurationPrototype, ConfigurationPrototype);

protected:
	static void _bind_methods() {}

public:
	int singers = 1;
	float values[FORMANT_PARAM_COUNT];
	// What moves a parameter: null for a parameter that stands still.
	Ref<ModulationSource> sources[FORMANT_PARAM_COUNT];
	float amounts[FORMANT_PARAM_COUNT] = {};

	SynthFormantConfigurationPrototype() {
		for (int i = 0; i < FORMANT_PARAM_COUNT; i++) {
			values[i] = FORMANT_PARAMS[i].def;
		}
	}

	static Ref<ADSR> envelope(float p_attack, float p_decay, float p_sustain, float p_release) {
		Ref<ADSR> source = memnew(ADSR);
		source->set_attack(p_attack);
		source->set_decay(p_decay);
		source->set_sustain(p_sustain);
		source->set_release(p_release);
		return source;
	}

	// The envelope adds p_amount to the parameter's value; on "amplitude" it is
	// the whole value.
	void move(FormantParam p_index, const Ref<ModulationSource> &p_source, float p_amount) {
		sources[p_index] = p_source;
		amounts[p_index] = p_amount;
	}
};

class SynthFormantPreset : public SynthPreset {
	GDCLASS(SynthFormantPreset, SynthPreset);

protected:
	static void _bind_methods() {}

	static Ref<SynthFormantConfigurationPrototype> build(int p_singers, float p_vowel, float p_size, float p_tension, float p_breath, float p_growl, float p_vibrato) {
		Ref<SynthFormantConfigurationPrototype> prototype = memnew(SynthFormantConfigurationPrototype);
		prototype->singers = p_singers;
		prototype->values[FORMANT_VOWEL] = p_vowel;
		prototype->values[FORMANT_SIZE] = p_size;
		prototype->values[FORMANT_TENSION] = p_tension;
		prototype->values[FORMANT_BREATH] = p_breath;
		prototype->values[FORMANT_GROWL] = p_growl;
		prototype->values[FORMANT_VIBRATO] = p_vibrato;
		return prototype;
	}

	static Ref<LFO> lfo(float p_rate) {
		Ref<LFO> source = memnew(LFO);
		source->set_rate(p_rate);
		return source;
	}
};

class SynthChoirAahPreset : public SynthFormantPreset {
	GDCLASS(SynthChoirAahPreset, SynthFormantPreset);

protected:
	static void _bind_methods() {}

public:
	virtual Ref<ConfigurationPrototype> get_configuration() override {
		Ref<SynthFormantConfigurationPrototype> p = build(5, 0.0f, 1.0f, 0.45f, 0.15f, 0.0f, 0.2f);
		p->move(FORMANT_AMPLITUDE, p->envelope(0.35f, 0.3f, 0.9f, 0.8f), 1.0f);
		return p;
	}
};

class SynthChoirOohPreset : public SynthFormantPreset {
	GDCLASS(SynthChoirOohPreset, SynthFormantPreset);

protected:
	static void _bind_methods() {}

public:
	virtual Ref<ConfigurationPrototype> get_configuration() override {
		Ref<SynthFormantConfigurationPrototype> p = build(5, 3.8f, 1.05f, 0.35f, 0.18f, 0.0f, 0.18f);
		p->move(FORMANT_AMPLITUDE, p->envelope(0.55f, 0.3f, 0.9f, 1.1f), 1.0f);
		return p;
	}
};

class SynthMonsterRoarPreset : public SynthFormantPreset {
	GDCLASS(SynthMonsterRoarPreset, SynthFormantPreset);

protected:
	static void _bind_methods() {}

public:
	virtual Ref<ConfigurationPrototype> get_configuration() override {
		// The mouth opens from "o" to "a" and the pitch falls.
		Ref<SynthFormantConfigurationPrototype> p = build(2, 3.0f, 1.9f, 0.8f, 0.3f, 0.75f, 0.0f);
		p->move(FORMANT_AMPLITUDE, p->envelope(0.09f, 1.5f, 0.0f, 0.5f), 1.0f);
		p->move(FORMANT_PITCH, p->envelope(0.12f, 1.3f, 0.0f, 0.5f), 7.0f);
		p->move(FORMANT_VOWEL, p->envelope(0.25f, 1.2f, 0.25f, 0.5f), -3.0f);
		return p;
	}
};

class SynthCreatureGrowlPreset : public SynthFormantPreset {
	GDCLASS(SynthCreatureGrowlPreset, SynthFormantPreset);

protected:
	static void _bind_methods() {}

public:
	virtual Ref<ConfigurationPrototype> get_configuration() override {
		Ref<SynthFormantConfigurationPrototype> p = build(1, 3.4f, 1.5f, 0.65f, 0.3f, 0.9f, 0.0f);
		p->move(FORMANT_AMPLITUDE, p->envelope(0.15f, 0.3f, 0.85f, 0.35f), 1.0f);
		p->move(FORMANT_VOWEL, lfo(0.8f), 0.5f);
		return p;
	}
};

class SynthGhostOohPreset : public SynthFormantPreset {
	GDCLASS(SynthGhostOohPreset, SynthFormantPreset);

protected:
	static void _bind_methods() {}

public:
	virtual Ref<ConfigurationPrototype> get_configuration() override {
		Ref<SynthFormantConfigurationPrototype> p = build(2, 4.0f, 0.95f, 0.15f, 0.55f, 0.0f, 0.55f);
		p->move(FORMANT_AMPLITUDE, p->envelope(0.7f, 0.5f, 0.85f, 1.4f), 1.0f);
		p->move(FORMANT_PITCH, lfo(0.23f), 0.6f);
		return p;
	}
};

class SynthRobotVoicePreset : public SynthFormantPreset {
	GDCLASS(SynthRobotVoicePreset, SynthFormantPreset);

protected:
	static void _bind_methods() {}

public:
	virtual Ref<ConfigurationPrototype> get_configuration() override {
		Ref<SynthFormantConfigurationPrototype> p = build(1, 1.0f, 1.0f, 0.95f, 0.0f, 0.0f, 0.0f);
		p->move(FORMANT_AMPLITUDE, p->envelope(0.005f, 0.05f, 1.0f, 0.05f), 1.0f);
		return p;
	}
};

class SynthCritterChirpPreset : public SynthFormantPreset {
	GDCLASS(SynthCritterChirpPreset, SynthFormantPreset);

protected:
	static void _bind_methods() {}

public:
	virtual Ref<ConfigurationPrototype> get_configuration() override {
		// A short rise on a small throat.
		Ref<SynthFormantConfigurationPrototype> p = build(1, 2.0f, 0.5f, 0.85f, 0.08f, 0.0f, 0.0f);
		p->move(FORMANT_AMPLITUDE, p->envelope(0.005f, 0.2f, 0.0f, 0.08f), 1.0f);
		p->values[FORMANT_PITCH] = -7.0f;
		p->move(FORMANT_PITCH, p->envelope(0.09f, 0.1f, 1.0f, 0.1f), 9.0f);
		p->move(FORMANT_VOWEL, p->envelope(0.1f, 0.1f, 0.5f, 0.1f), -1.5f);
		return p;
	}
};

} // namespace godot

#endif // FORMANT_SYNTH_PRESET_H
