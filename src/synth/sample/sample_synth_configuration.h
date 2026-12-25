#ifndef SAMPLE_SYNTH_CONFIGURATION_H
#define SAMPLE_SYNTH_CONFIGURATION_H

#include "../core/modulated_parameter.h"
#include "../core/synth_configuration.h"
#include "sample_engine.h"
#include <godot_cpp/classes/audio_stream_wav.hpp>

namespace godot {

// A sound for the sample engine: a recording played as an instrument. Every
// parameter has a base value property ("start") and a ModulatedParameter
// property ("start_modulation"). A new one has an envelope on the amplitude.
class SynthSampleConfiguration : public SynthConfiguration {
	GDCLASS(SynthSampleConfiguration, SynthConfiguration);

public:
	enum LoopMode {
		LOOP_FROM_FILE = SynthSampleEngine::LOOP_FROM_FILE,
		LOOP_OFF = SynthSampleEngine::LOOP_OFF,
		LOOP_FORWARD = SynthSampleEngine::LOOP_FORWARD,
		LOOP_PINGPONG = SynthSampleEngine::LOOP_PINGPONG,
	};

private:
	Ref<AudioStreamWAV> sample;
	int root_note = 60;
	LoopMode loop_mode = LOOP_FROM_FILE;
	int loop_begin = 0;
	int loop_end = 0;
	bool reverse = false;
	bool one_shot = false;
	bool granular = false;

	// Made for the first engine, shared by all of them.
	mutable std::shared_ptr<const SampleData> data;
	mutable bool decoded = false;
	void on_sample_changed();

	static Ref<ModulatedParameter> make_parameter(int p_index, float p_value);

protected:
	static void _bind_methods();
	// Hides the grain settings while `granular` is off. They stay stored.
	void _validate_property(PropertyInfo &p_property) const;

public:
	SynthSampleConfiguration();
	virtual ~SynthSampleConfiguration();

	virtual Ref<AudioStreamGeneratorEngine> create_engine() const override;

	void set_sample(const Ref<AudioStreamWAV> &p_sample);
	Ref<AudioStreamWAV> get_sample() const { return sample; }
	void set_root_note(int p_note);
	int get_root_note() const { return root_note; }
	void set_loop_mode(LoopMode p_mode);
	LoopMode get_loop_mode() const { return loop_mode; }
	void set_loop_begin(int p_frame);
	int get_loop_begin() const { return loop_begin; }
	void set_loop_end(int p_frame);
	int get_loop_end() const { return loop_end; }
	void set_reverse(bool p_reverse);
	bool get_reverse() const { return reverse; }
	void set_one_shot(bool p_one_shot);
	bool get_one_shot() const { return one_shot; }
	void set_granular(bool p_granular);
	bool get_granular() const { return granular; }

	void set_base_value(int p_index, float p_value);
	float get_base_value(int p_index) const;
	void set_modulation(int p_index, const Ref<ModulatedParameter> &p_param);
	Ref<ModulatedParameter> get_modulation(int p_index) const;

	// Wrappers, so this class binds the voice effect chain under its own name.
	void set_voice_effect_chain(const Ref<EffectChain> &p_chain) { set_effect_chain(p_chain); }
	Ref<EffectChain> get_voice_effect_chain() const { return get_effect_chain(); }
};

} // namespace godot

VARIANT_ENUM_CAST(godot::SynthSampleConfiguration::LoopMode);

#endif // SAMPLE_SYNTH_CONFIGURATION_H
