#pragma once
#include "synth_macros.h"
#include <godot_cpp/classes/resource.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/typed_array.hpp>

namespace godot {

class ModulatedParameter;
class AudioStreamGeneratorEngine;
class EffectChain;

class SynthConfiguration : public Resource {
	GDCLASS(SynthConfiguration, Resource);

private:
	Dictionary parameters;
	Ref<EffectChain> effect_chain;
	// Optional. Runs once on the stereo mix of all voices (after the per-voice
	// effect_chain), so delays and reverb cost the same for 1 or 32 voices.
	Ref<EffectChain> master_effect_chain;
	// Values the game sets by name (see SynthMacro).
	TypedArray<SynthMacro> macros;
	// Passes an edit of a macro on as `changed`, to the players.
	void on_macro_changed() { emit_changed(); }
	String output_bus = "Master";
	int mod_update_rate = 8; // Default to 8 - controls how often modulation values are updated
	// Output stage, applied to the player's whole output. Both off by default.
	bool soft_clip = false;
	float headroom_db = 0.0f;
	// Restart the oscillators' phase on every note, so each hit of a drum sounds
	// the same. Off: a reused voice's oscillators run on from where they stopped.
	bool reset_phase_on_note = false;

protected:
	// Called before the parameters are read.
	virtual void ensure_parameters() const {}
	bool has_parameters() const { return !parameters.is_empty(); }
	static void _bind_methods();
	void _validate_property(PropertyInfo &property) const;

public:
	SynthConfiguration();
	~SynthConfiguration();

	void set_parameter(const String &p_name, const Ref<ModulatedParameter> &p_param);
	Ref<ModulatedParameter> get_parameter(const String &p_name) const;
	Dictionary get_parameters() const;

	void set_effect_chain(const Ref<EffectChain> &p_chain);
	Ref<EffectChain> get_effect_chain() const;

	void set_master_effect_chain(const Ref<EffectChain> &p_chain);
	Ref<EffectChain> get_master_effect_chain() const;

	void set_macros(const TypedArray<SynthMacro> &p_macros);
	TypedArray<SynthMacro> get_macros() const { return macros; }

	void set_output_bus(const String &p_bus);
	String get_output_bus() const;

	void set_mod_update_rate(int p_rate);
	int get_mod_update_rate() const;

	// Soft clip instead of the hard clamp at full scale (see core/output_stage.h).
	void set_soft_clip(bool p_enabled);
	bool get_soft_clip() const;

	// Attenuation in dB (0..24) applied before the clip stage.
	void set_headroom_db(float p_db);
	float get_headroom_db() const;
	void set_reset_phase_on_note(bool p_enabled);
	bool get_reset_phase_on_note() const;

	virtual Ref<AudioStreamGeneratorEngine> create_engine() const;
};

} // namespace godot
