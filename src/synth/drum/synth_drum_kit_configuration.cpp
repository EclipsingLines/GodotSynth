#include "synth_drum_kit_configuration.h"
#include "../core/engine_factory.h"
#include "../effects/effect_chain.h"
#include "../layers/synth_layered_engine.h"
#include "../va/va_synth_configuration.h"
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {

void SynthDrumKitConfiguration::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_pieces", "pieces"), &SynthDrumKitConfiguration::set_pieces);
	ClassDB::bind_method(D_METHOD("get_pieces"), &SynthDrumKitConfiguration::get_pieces);
	ADD_PROPERTY(PropertyInfo(Variant::ARRAY, "pieces", PROPERTY_HINT_TYPE_STRING, String::num(Variant::OBJECT) + "/" + String::num(PROPERTY_HINT_RESOURCE_TYPE) + ":SynthDrumKitPiece"), "set_pieces", "get_pieces");

	// The methods are bound on SynthConfiguration by the classes registered before.
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "effect_chain", PROPERTY_HINT_RESOURCE_TYPE, "EffectChain"), "set_effect_chain", "get_effect_chain");
}

void SynthDrumKitConfiguration::set_pieces(const TypedArray<SynthDrumKitPiece> &p_pieces) {
	pieces = p_pieces;
	warned = false;
	warn_if_too_many();
	emit_changed();
}

void SynthDrumKitConfiguration::warn_if_too_many() const {
	if (!warned && pieces.size() > MAX_PIECES) {
		warned = true;
		UtilityFunctions::push_warning("SynthDrumKitConfiguration: more than 32 pieces, only the first 32 play.");
	}
}

bool SynthDrumKitConfiguration::parse_piece_name(const String &p_name, int &r_index, String &r_rest) {
	const int dot = p_name.find(".");
	if (!p_name.begins_with("piece") || (dot != 6 && dot != 7)) {
		return false;
	}
	int index = 0;
	for (int i = 5; i < dot; i++) {
		if (p_name[i] < '0' || p_name[i] > '9') {
			return false;
		}
		index = index * 10 + (int)(p_name[i] - '0');
	}
	r_index = index;
	r_rest = p_name.substr(dot + 1);
	return !r_rest.is_empty();
}

Ref<ModulatedParameter> SynthDrumKitConfiguration::resolve_sound_parameter(const String &p_name) {
	int index = 0;
	String rest;
	if (!parse_piece_name(p_name, index, rest)) {
		return SynthConfiguration::resolve_sound_parameter(p_name);
	}
	if (index >= get_piece_count() || get_piece(index).is_null()) {
		return Ref<ModulatedParameter>();
	}
	const Ref<SynthDrumKitPiece> piece = get_piece(index);
	if (rest == "volume") {
		return piece->get_volume_parameter();
	}
	if (rest == "pan") {
		return piece->get_pan_parameter();
	}
	const Ref<SynthConfiguration> inner = piece->get_configuration();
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

Ref<AudioStreamGeneratorEngine> SynthDrumKitConfiguration::create_engine() const {
	warn_if_too_many(); // Also for a piece appended in place
	Ref<SynthLayeredEngine> engine = memnew(SynthLayeredEngine);
	engine->set_kit();
	int same_key[128] = {};
	for (int i = 0; i < get_piece_count(); i++) {
		const Ref<SynthDrumKitPiece> piece = get_piece(i);
		SynthLayeredEngine::Part part;
		if (piece.is_valid() && piece->get_configuration().is_valid()) {
			part.engine = EngineFactory::create_engine_from_config(piece->get_configuration());
			part.volume = piece->get_volume_parameter()->duplicate();
			part.pan = piece->get_pan_parameter()->duplicate();
			part.key = piece->get_key();
			part.offset = piece->get_sounding_note() - (float)part.key;
			part.enabled = piece->is_enabled();
			part.choke = piece->get_choke_group() > 0 ? 1u << (piece->get_choke_group() - 1) : 0u;
			// So that the only piece of a key sounds as it does alone, and two on
			// one key do not draw the same noise.
			part.salt = same_key[part.key]++;
		}
		engine->add_part(part);
	}

	// On every voice, so that a note can set it as a control.
	Ref<ModulatedParameter> seed = memnew(ModulatedParameter);
	seed->set_mod_max(16777215.0f);
	engine->set_parameter("seed", seed);

	// Semitones for all pieces.
	Ref<ModulatedParameter> pitch = memnew(ModulatedParameter);
	pitch->set_mod_min(-48.0f);
	pitch->set_mod_max(48.0f);
	engine->set_parameter("pitch", pitch);

	if (get_effect_chain().is_valid()) {
		// Two sides from the start: a pan moved later must not find the right-hand
		// side of the effects empty.
		engine->set_stereo();
		engine->set_effect_chain(get_effect_chain()->duplicate());
	}
	return engine;
}

} // namespace godot
