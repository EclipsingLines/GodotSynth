#ifndef SYNTH_LAYERED_CONFIGURATION_H
#define SYNTH_LAYERED_CONFIGURATION_H

#include "../core/synth_configuration.h"
#include "synth_layer.h"
#include <godot_cpp/variant/typed_array.hpp>

namespace godot {

// An instrument made of up to MAX_LAYERS sounds that play each note together.
class SynthLayeredConfiguration : public SynthConfiguration {
	GDCLASS(SynthLayeredConfiguration, SynthConfiguration)

private:
	TypedArray<SynthLayer> layers;
	mutable bool warned = false;

	void warn_if_too_many() const;

protected:
	static void _bind_methods();

public:
	bool uses_tuning() const override;
	static constexpr int MAX_LAYERS = 4;

	void set_layers(const TypedArray<SynthLayer> &p_layers);
	TypedArray<SynthLayer> get_layers() const { return layers; }
	// Layers that count: the first MAX_LAYERS entries.
	int get_layer_count() const { return MIN((int)layers.size(), (int)MAX_LAYERS); }
	Ref<SynthLayer> get_layer(int p_index) const { return layers[p_index]; }

	virtual Ref<ModulatedParameter> resolve_sound_parameter(const String &p_name) override;
	virtual Ref<AudioStreamGeneratorEngine> create_engine() const override;

	// "layer<i>.<rest>": returns true and fills r_index and r_rest.
	static bool parse_layer_name(const String &p_name, int &r_index, String &r_rest);
};

} // namespace godot

#endif // SYNTH_LAYERED_CONFIGURATION_H
