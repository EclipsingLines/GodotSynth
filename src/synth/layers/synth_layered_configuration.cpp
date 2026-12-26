#include "synth_layered_configuration.h"
#include "../core/engine_factory.h"
#include "../drum/synth_drum_kit_configuration.h"
#include "../effects/effect_chain.h"
#include "../va/va_synth_configuration.h"
#include "synth_layered_engine.h"
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {

void SynthLayeredConfiguration::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_layers", "layers"), &SynthLayeredConfiguration::set_layers);
	ClassDB::bind_method(D_METHOD("get_layers"), &SynthLayeredConfiguration::get_layers);
	ADD_PROPERTY(PropertyInfo(Variant::ARRAY, "layers", PROPERTY_HINT_TYPE_STRING, String::num(Variant::OBJECT) + "/" + String::num(PROPERTY_HINT_RESOURCE_TYPE) + ":SynthLayer"), "set_layers", "get_layers");

	// The methods are bound on SynthConfiguration by the classes registered before.
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "effect_chain", PROPERTY_HINT_RESOURCE_TYPE, "EffectChain"), "set_effect_chain", "get_effect_chain");
}

void SynthLayeredConfiguration::set_layers(const TypedArray<SynthLayer> &p_layers) {
	layers = p_layers;
	warned = false;
	warn_if_too_many();
	emit_changed();
}

void SynthLayeredConfiguration::warn_if_too_many() const {
	if (!warned && layers.size() > MAX_LAYERS) {
		warned = true;
		UtilityFunctions::push_warning("SynthLayeredConfiguration: more than 4 layers, only the first 4 play.");
	}
}

bool SynthLayeredConfiguration::parse_layer_name(const String &p_name, int &r_index, String &r_rest) {
	const int dot = p_name.find(".");
	if (!p_name.begins_with("layer") || dot != 6 || p_name[5] < '0' || p_name[5] > '9') {
		return false;
	}
	r_index = (int)(p_name[5] - '0');
	r_rest = p_name.substr(dot + 1);
	return !r_rest.is_empty();
}

Ref<ModulatedParameter> SynthLayeredConfiguration::resolve_sound_parameter(const String &p_name) {
	int index = 0;
	String rest;
	if (!parse_layer_name(p_name, index, rest)) {
		return SynthConfiguration::resolve_sound_parameter(p_name);
	}
	if (index >= get_layer_count() || get_layer(index).is_null()) {
		return Ref<ModulatedParameter>();
	}
	const Ref<SynthLayer> layer = get_layer(index);
	if (rest == "volume") {
		return layer->get_volume_parameter();
	}
	const Ref<SynthConfiguration> inner = layer->get_configuration();
	if (inner.is_null()) {
		return Ref<ModulatedParameter>();
	}
	// The unison settings have no parameter until one is set.
	VASynthConfiguration *va = Object::cast_to<VASynthConfiguration>(inner.ptr());
	if (va != nullptr) {
		va->require_optional_parameter(rest);
	}
	return inner->resolve_sound_parameter(rest);
}

// A kit layer needs its keys as they are, and a sound of drums alone is a drum.
bool SynthLayeredConfiguration::uses_tuning() const {
	bool pitched = false;
	bool any = false;
	for (int i = 0; i < get_layer_count(); i++) {
		const Ref<SynthLayer> layer = get_layer(i);
		if (layer.is_null() || layer->get_configuration().is_null()) {
			continue;
		}
		const Ref<SynthConfiguration> inner = layer->get_configuration();
		if (Object::cast_to<SynthDrumKitConfiguration>(inner.ptr()) != nullptr) {
			return false;
		}
		any = true;
		pitched = pitched || inner->uses_tuning();
	}
	return pitched || !any;
}

Ref<AudioStreamGeneratorEngine> SynthLayeredConfiguration::create_engine() const {
	warn_if_too_many(); // Also for a fifth layer appended in place
	Ref<SynthLayeredEngine> engine = memnew(SynthLayeredEngine);
	for (int i = 0; i < get_layer_count(); i++) {
		const Ref<SynthLayer> layer = get_layer(i);
		SynthLayeredEngine::Part part;
		if (layer.is_valid() && layer->get_configuration().is_valid()) {
			part.engine = EngineFactory::create_engine_from_config(layer->get_configuration());
			part.volume = layer->get_volume_parameter()->duplicate();
			part.key_low = layer->get_key_low();
			part.key_high = layer->get_key_high();
			part.velocity_low = layer->get_velocity_low();
			part.velocity_high = layer->get_velocity_high();
			part.offset = layer->get_transpose() + layer->get_detune() / 100.0f;
			part.enabled = layer->is_enabled();
		}
		engine->add_part(part);
	}

	// On every voice, so that a note can set it as a control.
	Ref<ModulatedParameter> seed = memnew(ModulatedParameter);
	seed->set_mod_max(16777215.0f);
	engine->set_parameter("seed", seed);

	// Semitones for all layers, for the controls that bend a note (sound effects).
	Ref<ModulatedParameter> pitch = memnew(ModulatedParameter);
	pitch->set_mod_min(-48.0f);
	pitch->set_mod_max(48.0f);
	engine->set_parameter("pitch", pitch);

	// After the layers: a chain over a stereo layer needs two sides.
	if (get_effect_chain().is_valid()) {
		engine->set_effect_chain(get_effect_chain()->duplicate());
	}
	return engine;
}

} // namespace godot
