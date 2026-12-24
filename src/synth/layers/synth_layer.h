#ifndef SYNTH_LAYER_H
#define SYNTH_LAYER_H

#include "../core/modulated_parameter.h"
#include "../core/synth_configuration.h"
#include <godot_cpp/classes/resource.hpp>

namespace godot {

// One sound of a SynthLayeredConfiguration, and the notes it plays.
class SynthLayer : public Resource {
	GDCLASS(SynthLayer, Resource)

private:
	Ref<SynthConfiguration> configuration;
	int key_low = 0;
	int key_high = 127;
	float velocity_low = 0.0f;
	float velocity_high = 1.0f;
	float transpose = 0.0f;
	float detune = 0.0f;
	bool enabled = true;
	// The level, as a linear gain: what "layer<i>.volume" moves and what
	// volume_db is read from, so that the two are one value.
	Ref<ModulatedParameter> volume;

protected:
	static void _bind_methods();

public:
	static constexpr float MIN_VOLUME_DB = -80.0f;
	static constexpr float MAX_VOLUME_DB = 24.0f;
	// MAX_VOLUME_DB as a gain: the most "layer<i>.volume" plays.
	static constexpr float MAX_GAIN = 15.848932f;

	SynthLayer();

	void set_configuration(const Ref<SynthConfiguration> &p_configuration);
	Ref<SynthConfiguration> get_configuration() const { return configuration; }
	void set_key_low(int p_key);
	int get_key_low() const { return key_low; }
	void set_key_high(int p_key);
	int get_key_high() const { return key_high; }
	void set_velocity_low(float p_velocity);
	float get_velocity_low() const { return velocity_low; }
	void set_velocity_high(float p_velocity);
	float get_velocity_high() const { return velocity_high; }
	void set_transpose(float p_semitones);
	float get_transpose() const { return transpose; }
	void set_detune(float p_cents);
	float get_detune() const { return detune; }
	void set_volume_db(float p_db);
	float get_volume_db() const;
	void set_enabled(bool p_enabled);
	bool is_enabled() const { return enabled; }

	Ref<ModulatedParameter> get_volume_parameter() const { return volume; }
};

} // namespace godot

#endif // SYNTH_LAYER_H
