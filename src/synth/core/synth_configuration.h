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

public:
	// False for a sound whose note picks what plays, as in a drum kit: a tuning leaves it alone.
	virtual bool uses_tuning() const { return true; }
	// How many notes sound at once, and what a note does to the one before.
	enum VoiceMode {
		VOICE_POLY, ///< Each note has its own voice.
		VOICE_MONO, ///< One voice; each note starts a new attack.
		VOICE_LEGATO, ///< One voice; a note that starts while another is held takes over without a new attack.
	};
	enum GlideMode {
		GLIDE_OVERLAP, ///< Only when notes overlap.
		GLIDE_ALWAYS, ///< From the last note played, also after a gap.
	};

private:
	VoiceMode voice_mode = VOICE_POLY;
	float glide_time = 0.0f;
	GlideMode glide_mode = GLIDE_OVERLAP;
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
	// How much each note may differ from the last: cents, dB and octaves.
	float vary_pitch = 0.0f;
	float vary_volume = 0.0f;
	float vary_tone = 0.0f;

protected:
	// Called before the parameters are read.
	virtual void ensure_parameters() const {}
	bool has_parameters() const { return !parameters.is_empty(); }
	// Without ensure_parameters().
	const Dictionary &raw_parameters() const { return parameters; }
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

	static constexpr float MAX_VARY_PITCH = 4800.0f; // Cents
	static constexpr float MAX_VARY_VOLUME = 12.0f; // dB
	static constexpr float MAX_VARY_TONE = 2.0f; // Octaves
	// Each note is up to this much sharp or flat.
	void set_vary_pitch(float p_cents);
	float get_vary_pitch() const { return vary_pitch; }
	// Each note is up to this much quieter.
	void set_vary_volume(float p_db);
	float get_vary_volume() const { return vary_volume; }
	// The cutoff of the voice filters moves up to this much up or down.
	void set_vary_tone(float p_octaves);
	float get_vary_tone() const { return vary_tone; }

	void set_voice_mode(VoiceMode p_mode);
	VoiceMode get_voice_mode() const { return voice_mode; }
	// Seconds a note takes to slide to its pitch, 0 for none.
	void set_glide_time(float p_seconds);
	float get_glide_time() const { return glide_time; }
	void set_glide_mode(GlideMode p_mode);
	GlideMode get_glide_mode() const { return glide_mode; }

	virtual Ref<AudioStreamGeneratorEngine> create_engine() const;

	// Main thread: the parameter a name stands for in this sound: one of its own
	// or "fx<i>.<param>" of its effect chain.
	virtual Ref<ModulatedParameter> resolve_sound_parameter(const String &p_name);
};

} // namespace godot
VARIANT_ENUM_CAST(godot::SynthConfiguration::VoiceMode);
VARIANT_ENUM_CAST(godot::SynthConfiguration::GlideMode);
