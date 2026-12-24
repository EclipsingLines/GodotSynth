#pragma once
#include "../core/synth_configuration.h"
#include "../core/wave_helper.h"
#include "../mod/adsr/adsr.h"

namespace godot {

class VASynthPreset;

class VASynthConfiguration : public SynthConfiguration {
	GDCLASS(VASynthConfiguration, SynthConfiguration);

private:
	// VA-specific properties. Defaults match VADefaultPreset, which the constructor
	// only applies in the editor; without them these were uninitialized at runtime.
	WaveHelper::WaveType bottom_waveform = WaveHelper::SINE;
	WaveHelper::WaveType middle_waveform = WaveHelper::TRIANGLE;
	WaveHelper::WaveType top_waveform = WaveHelper::NOISE;
	float waveform_position = 0.5f;
	Ref<VASynthPreset> preset; // Last one assigned; not saved

	// In a running game new() has no parameters until something reads them: then
	// the default preset's are filled in. Loading a resource only sets
	// properties, so what a file leaves out stays out, as long as it holds any
	// parameter. Base values set before that are kept for the filling in.
	enum { BASE_COUNT = 4 };
	float early_values[BASE_COUNT] = {};
	bool has_early_value[BASE_COUNT] = {};
	void set_base_value(int p_index, const char *p_name, float p_value);
	// Whether it has parameters of the sound itself. The unison ones are there
	// only once set, and say nothing about the others.
	bool has_sound_parameters() const;

	int unison = 1;
	Ref<ModulatedParameter> find_unison_parameter(const char *p_name) const;
	void set_unison_value(const char *p_name, float p_value);
	void set_unison_source(const char *p_name, const Ref<ModulatedParameter> &p_param);

protected:
	static void _bind_methods();
	virtual void ensure_parameters() const override;
	void _validate_property(PropertyInfo &p_property) const;

public:
	// Static parameter name constants
	static const char *PARAM_WAVEFORM;
	static const char *PARAM_AMPLITUDE;
	static const char *PARAM_PITCH;
	static const char *PARAM_PULSE_WIDTH;
	// Not a sound setting: a note with a seed of 1 or more is reproducible.
	static const char *PARAM_SEED;
	static const char *PARAM_UNISON_DETUNE;
	static const char *PARAM_UNISON_SPREAD;
	static constexpr float DEFAULT_UNISON_DETUNE = 15.0f;
	static constexpr float MAX_UNISON_DETUNE = 100.0f;
	VASynthConfiguration();
	virtual ~VASynthConfiguration();

	// Implementation of the abstract method
	virtual Ref<AudioStreamGeneratorEngine> create_engine() const override;

	// Waveform setters/getters
	void set_bottom_waveform(WaveHelper::WaveType p_type);
	WaveHelper::WaveType get_bottom_waveform() const;

	void set_middle_waveform(WaveHelper::WaveType p_type);
	WaveHelper::WaveType get_middle_waveform() const;

	void set_top_waveform(WaveHelper::WaveType p_type);
	WaveHelper::WaveType get_top_waveform() const;

	// Direct modulated parameter accessors
	void set_waveform_parameter(const Ref<ModulatedParameter> &p_param);
	Ref<ModulatedParameter> get_waveform_parameter() const;
	void set_waveform_base_value(float p_value);
	float get_waveform_base_value() const;

	void set_amplitude_parameter(const Ref<ModulatedParameter> &p_param);
	Ref<ModulatedParameter> get_amplitude_parameter() const;
	void set_amplitude_base_value(float p_value);
	float get_amplitude_base_value() const;

	void set_pitch_parameter(const Ref<ModulatedParameter> &p_param);
	Ref<ModulatedParameter> get_pitch_parameter() const;
	void set_pitch_base_value(float p_value);
	float get_pitch_base_value() const;

	void set_pulse_width_parameter(const Ref<ModulatedParameter> &p_param);
	Ref<ModulatedParameter> get_pulse_width_parameter() const;
	void set_pulse_width_base_value(float p_value);
	float get_pulse_width_base_value() const;

	void set_unison(int p_count);
	int get_unison() const { return unison; }
	// A detached parameter with the range and default of "unison_detune" or
	// "unison_spread".
	static Ref<ModulatedParameter> make_unison_parameter(const String &p_name);
	// The configuration's own one, made if it has none; null for other names.
	Ref<ModulatedParameter> require_unison_parameter(const String &p_name);
	void set_unison_detune(float p_cents);
	float get_unison_detune() const;
	void set_unison_detune_parameter(const Ref<ModulatedParameter> &p_param);
	Ref<ModulatedParameter> get_unison_detune_parameter() const;
	void set_unison_spread(float p_spread);
	float get_unison_spread() const;
	void set_unison_spread_parameter(const Ref<ModulatedParameter> &p_param);
	Ref<ModulatedParameter> get_unison_spread_parameter() const;

	// Preset management
	void set_preset(const Ref<VASynthPreset> &p_preset);
	Ref<VASynthPreset> get_preset() const;
};

} // namespace godot
