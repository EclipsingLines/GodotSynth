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
	// Whether it has parameters of the sound itself. The unison and oscillator B
	// ones are there only once set, and say nothing about the others.
	bool has_sound_parameters() const;

	int unison = 1;
	bool osc_b = false;
	bool osc_b_sync = false;
	WaveHelper::WaveType osc_b_waveform = WaveHelper::SAW;
	// The parameters of unison and of oscillator B: there only once set.
	Ref<ModulatedParameter> find_optional_parameter(const char *p_name) const;
	float get_optional_value(const char *p_name) const;
	void set_optional_value(const char *p_name, float p_value);
	void set_optional_source(const char *p_name, const Ref<ModulatedParameter> &p_param);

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
	static const char *PARAM_OSC_B_PITCH;
	static const char *PARAM_OSC_B_MIX;
	static const char *PARAM_OSC_B_RING;
	static const char *PARAM_OSC_B_FM;
	static constexpr float MAX_OSC_B_PITCH = 48.0f;
	static constexpr float DEFAULT_OSC_B_MIX = 0.5f;
	static constexpr float MAX_OSC_B_FM = 12.0f; // Radians
	// Those that only exist once set, each in its place.
	static constexpr int OPTIONAL_COUNT = 6;
	static const char *const OPTIONAL_NAMES[OPTIONAL_COUNT];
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
	// A detached parameter with the range and default of one of OPTIONAL_NAMES.
	static Ref<ModulatedParameter> make_optional_parameter(const String &p_name);
	// The configuration's own one, made if it has none; null for other names.
	Ref<ModulatedParameter> require_optional_parameter(const String &p_name);
	void set_unison_detune(float p_cents);
	float get_unison_detune() const;
	void set_unison_detune_parameter(const Ref<ModulatedParameter> &p_param);
	Ref<ModulatedParameter> get_unison_detune_parameter() const;
	void set_unison_spread(float p_spread);
	float get_unison_spread() const;
	void set_unison_spread_parameter(const Ref<ModulatedParameter> &p_param);
	Ref<ModulatedParameter> get_unison_spread_parameter() const;

	void set_osc_b(bool p_enabled);
	bool get_osc_b() const { return osc_b; }
	void set_osc_b_sync(bool p_sync);
	bool get_osc_b_sync() const { return osc_b_sync; }
	void set_osc_b_waveform(WaveHelper::WaveType p_type);
	WaveHelper::WaveType get_osc_b_waveform() const { return osc_b_waveform; }
	void set_osc_b_pitch(float p_value);
	float get_osc_b_pitch() const;
	void set_osc_b_pitch_parameter(const Ref<ModulatedParameter> &p_param);
	Ref<ModulatedParameter> get_osc_b_pitch_parameter() const;
	void set_osc_b_mix(float p_value);
	float get_osc_b_mix() const;
	void set_osc_b_mix_parameter(const Ref<ModulatedParameter> &p_param);
	Ref<ModulatedParameter> get_osc_b_mix_parameter() const;
	void set_osc_b_ring(float p_value);
	float get_osc_b_ring() const;
	void set_osc_b_ring_parameter(const Ref<ModulatedParameter> &p_param);
	Ref<ModulatedParameter> get_osc_b_ring_parameter() const;
	void set_osc_b_fm(float p_value);
	float get_osc_b_fm() const;
	void set_osc_b_fm_parameter(const Ref<ModulatedParameter> &p_param);
	Ref<ModulatedParameter> get_osc_b_fm_parameter() const;

	// Preset management
	void set_preset(const Ref<VASynthPreset> &p_preset);
	Ref<VASynthPreset> get_preset() const;
};

} // namespace godot
