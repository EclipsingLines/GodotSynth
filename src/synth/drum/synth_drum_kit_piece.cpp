#include "synth_drum_kit_piece.h"
#include "../layers/synth_layered_configuration.h"
#include "drum_synth_configuration.h"
#include "synth_drum_kit_configuration.h"
#include <cmath>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/callable_method_pointer.hpp>

namespace godot {

void SynthDrumKitPiece::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_configuration", "configuration"), &SynthDrumKitPiece::set_configuration);
	ClassDB::bind_method(D_METHOD("get_configuration"), &SynthDrumKitPiece::get_configuration);
	ClassDB::bind_method(D_METHOD("set_enabled", "enabled"), &SynthDrumKitPiece::set_enabled);
	ClassDB::bind_method(D_METHOD("is_enabled"), &SynthDrumKitPiece::is_enabled);
	ClassDB::bind_method(D_METHOD("set_key", "key"), &SynthDrumKitPiece::set_key);
	ClassDB::bind_method(D_METHOD("get_key"), &SynthDrumKitPiece::get_key);
	ClassDB::bind_method(D_METHOD("set_play_note", "note"), &SynthDrumKitPiece::set_play_note);
	ClassDB::bind_method(D_METHOD("get_play_note"), &SynthDrumKitPiece::get_play_note);
	ClassDB::bind_method(D_METHOD("set_volume_db", "db"), &SynthDrumKitPiece::set_volume_db);
	ClassDB::bind_method(D_METHOD("get_volume_db"), &SynthDrumKitPiece::get_volume_db);
	ClassDB::bind_method(D_METHOD("set_pan", "pan"), &SynthDrumKitPiece::set_pan);
	ClassDB::bind_method(D_METHOD("get_pan"), &SynthDrumKitPiece::get_pan);
	ClassDB::bind_method(D_METHOD("set_choke_group", "group"), &SynthDrumKitPiece::set_choke_group);
	ClassDB::bind_method(D_METHOD("get_choke_group"), &SynthDrumKitPiece::get_choke_group);
	ClassDB::bind_method(D_METHOD("get_sounding_note"), &SynthDrumKitPiece::get_sounding_note);

	ADD_PROPERTY(PropertyInfo(Variant::INT, "key", PROPERTY_HINT_RANGE, "0,127,1"), "set_key", "get_key");
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "configuration", PROPERTY_HINT_RESOURCE_TYPE, "SynthConfiguration"), "set_configuration", "get_configuration");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "enabled"), "set_enabled", "is_enabled");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "play_note", PROPERTY_HINT_RANGE, "-1,127,1"), "set_play_note", "get_play_note");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "volume_db", PROPERTY_HINT_RANGE, "-80,24,0.1,suffix:dB"), "set_volume_db", "get_volume_db");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "pan", PROPERTY_HINT_RANGE, "0,1,0.01"), "set_pan", "get_pan");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "choke_group", PROPERTY_HINT_RANGE, "0,16,1"), "set_choke_group", "get_choke_group");
}

SynthDrumKitPiece::SynthDrumKitPiece() {
	volume.instantiate();
	volume->set_mod_max(16.0f);
	volume->set_base_value(1.0f);
	pan.instantiate();
	pan->set_mod_min(0.0f);
	pan->set_mod_max(1.0f);
	pan->set_base_value(0.5f);
	// A change by name is a change of the resource.
	volume->connect("changed", callable_mp(static_cast<Resource *>(this), &Resource::emit_changed));
	pan->connect("changed", callable_mp(static_cast<Resource *>(this), &Resource::emit_changed));
}

void SynthDrumKitPiece::set_configuration(const Ref<SynthConfiguration> &p_configuration) {
	// Refused here, so that no cycle of sounds can be made.
	ERR_FAIL_COND_MSG(Object::cast_to<SynthLayeredConfiguration>(p_configuration.ptr()) != nullptr,
			"SynthDrumKitPiece: a layered sound cannot be a piece. Give its layers a piece each, with the same key.");
	ERR_FAIL_COND_MSG(Object::cast_to<SynthDrumKitConfiguration>(p_configuration.ptr()) != nullptr,
			"SynthDrumKitPiece: a drum kit cannot be a piece.");
	configuration = p_configuration;
	emit_changed();
}

void SynthDrumKitPiece::set_key(int p_key) {
	key = CLAMP(p_key, 0, 127);
	emit_changed();
}

void SynthDrumKitPiece::set_play_note(int p_note) {
	play_note = CLAMP(p_note, -1, 127);
	emit_changed();
}

void SynthDrumKitPiece::set_volume_db(float p_db) {
	ERR_FAIL_COND_MSG(!Math::is_finite(p_db), "SynthDrumKitPiece: volume_db must be finite.");
	const float db = CLAMP(p_db, MIN_VOLUME_DB, MAX_VOLUME_DB);
	// The lowest step is silence, which has no number in dB.
	volume->set_base_value(db > MIN_VOLUME_DB ? (float)std::pow(10.0, db / 20.0) : 0.0f);
}

float SynthDrumKitPiece::get_volume_db() const {
	const float gain = volume->get_base_value();
	if (!(gain > 0.0f)) {
		return MIN_VOLUME_DB;
	}
	// Rounded, so that what was set reads and saves as it was.
	const double db = Math::snapped(20.0 * std::log10((double)gain), 0.0001);
	return (float)CLAMP(db, (double)MIN_VOLUME_DB, (double)MAX_VOLUME_DB);
}

void SynthDrumKitPiece::set_pan(float p_pan) {
	ERR_FAIL_COND_MSG(!Math::is_finite(p_pan), "SynthDrumKitPiece: pan must be finite.");
	pan->set_base_value(CLAMP(p_pan, 0.0f, 1.0f));
}

void SynthDrumKitPiece::set_choke_group(int p_group) {
	choke_group = CLAMP(p_group, 0, CHOKE_GROUPS);
	emit_changed();
}

void SynthDrumKitPiece::set_enabled(bool p_enabled) {
	enabled = p_enabled;
	emit_changed();
}

float SynthDrumKitPiece::get_sounding_note() const {
	if (play_note >= 0) {
		return (float)play_note;
	}
	if (configuration.is_valid() && configuration->has_meta("synth_note")) {
		const Variant note = configuration->get_meta("synth_note");
		if (note.get_type() == Variant::INT || note.get_type() == Variant::FLOAT) {
			const float value = note;
			if (value >= 0.0f && value <= 127.0f) {
				return value;
			}
		}
	}
	const SynthDrumConfiguration *drum = Object::cast_to<SynthDrumConfiguration>(configuration.ptr());
	return drum != nullptr ? SynthDrumEngine::get_natural_note(drum->get_model()) : (float)key;
}

} // namespace godot
