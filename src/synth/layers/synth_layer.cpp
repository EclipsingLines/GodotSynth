#include "synth_layer.h"
#include "../drum/synth_drum_kit_configuration.h"
#include "synth_layered_configuration.h"
#include <cmath>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/callable_method_pointer.hpp>

namespace godot {

void SynthLayer::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_configuration", "configuration"), &SynthLayer::set_configuration);
	ClassDB::bind_method(D_METHOD("get_configuration"), &SynthLayer::get_configuration);
	ClassDB::bind_method(D_METHOD("set_enabled", "enabled"), &SynthLayer::set_enabled);
	ClassDB::bind_method(D_METHOD("is_enabled"), &SynthLayer::is_enabled);
	ClassDB::bind_method(D_METHOD("set_key_low", "key"), &SynthLayer::set_key_low);
	ClassDB::bind_method(D_METHOD("get_key_low"), &SynthLayer::get_key_low);
	ClassDB::bind_method(D_METHOD("set_key_high", "key"), &SynthLayer::set_key_high);
	ClassDB::bind_method(D_METHOD("get_key_high"), &SynthLayer::get_key_high);
	ClassDB::bind_method(D_METHOD("set_velocity_low", "velocity"), &SynthLayer::set_velocity_low);
	ClassDB::bind_method(D_METHOD("get_velocity_low"), &SynthLayer::get_velocity_low);
	ClassDB::bind_method(D_METHOD("set_velocity_high", "velocity"), &SynthLayer::set_velocity_high);
	ClassDB::bind_method(D_METHOD("get_velocity_high"), &SynthLayer::get_velocity_high);
	ClassDB::bind_method(D_METHOD("set_transpose", "semitones"), &SynthLayer::set_transpose);
	ClassDB::bind_method(D_METHOD("get_transpose"), &SynthLayer::get_transpose);
	ClassDB::bind_method(D_METHOD("set_detune", "cents"), &SynthLayer::set_detune);
	ClassDB::bind_method(D_METHOD("get_detune"), &SynthLayer::get_detune);
	ClassDB::bind_method(D_METHOD("set_volume_db", "db"), &SynthLayer::set_volume_db);
	ClassDB::bind_method(D_METHOD("get_volume_db"), &SynthLayer::get_volume_db);

	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "configuration", PROPERTY_HINT_RESOURCE_TYPE, "SynthConfiguration"), "set_configuration", "get_configuration");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "enabled"), "set_enabled", "is_enabled");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "key_low", PROPERTY_HINT_RANGE, "0,127,1"), "set_key_low", "get_key_low");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "key_high", PROPERTY_HINT_RANGE, "0,127,1"), "set_key_high", "get_key_high");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "velocity_low", PROPERTY_HINT_RANGE, "0,1,0.01"), "set_velocity_low", "get_velocity_low");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "velocity_high", PROPERTY_HINT_RANGE, "0,1,0.01"), "set_velocity_high", "get_velocity_high");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "transpose", PROPERTY_HINT_RANGE, "-48,48,1,or_less,or_greater,suffix:st"), "set_transpose", "get_transpose");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "detune", PROPERTY_HINT_RANGE, "-100,100,0.1,or_less,or_greater,suffix:ct"), "set_detune", "get_detune");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "volume_db", PROPERTY_HINT_RANGE, "-80,24,0.1,suffix:dB"), "set_volume_db", "get_volume_db");
}

SynthLayer::SynthLayer() {
	volume.instantiate();
	volume->set_mod_max(16.0f);
	volume->set_base_value(1.0f);
	// A change by name is a change of the resource, as one of volume_db.
	volume->connect("changed", callable_mp(static_cast<Resource *>(this), &Resource::emit_changed));
}

void SynthLayer::set_configuration(const Ref<SynthConfiguration> &p_configuration) {
	// Refused here, so that no cycle of layered sounds can be made.
	ERR_FAIL_COND_MSG(Object::cast_to<SynthLayeredConfiguration>(p_configuration.ptr()) != nullptr,
			"SynthLayer: a layered sound cannot be a layer. Add its layers to the outer sound instead.");
	ERR_FAIL_COND_MSG(Object::cast_to<SynthDrumKitConfiguration>(p_configuration.ptr()) != nullptr,
			"SynthLayer: a drum kit cannot be a layer. Add the drum's own sound instead.");
	configuration = p_configuration;
	emit_changed();
}

void SynthLayer::set_key_low(int p_key) {
	key_low = CLAMP(p_key, 0, 127);
	emit_changed();
}

void SynthLayer::set_key_high(int p_key) {
	key_high = CLAMP(p_key, 0, 127);
	emit_changed();
}

void SynthLayer::set_velocity_low(float p_velocity) {
	ERR_FAIL_COND_MSG(!Math::is_finite(p_velocity), "SynthLayer: velocity_low must be finite.");
	velocity_low = CLAMP(p_velocity, 0.0f, 1.0f);
	emit_changed();
}

void SynthLayer::set_velocity_high(float p_velocity) {
	ERR_FAIL_COND_MSG(!Math::is_finite(p_velocity), "SynthLayer: velocity_high must be finite.");
	velocity_high = CLAMP(p_velocity, 0.0f, 1.0f);
	emit_changed();
}

void SynthLayer::set_transpose(float p_semitones) {
	ERR_FAIL_COND_MSG(!Math::is_finite(p_semitones), "SynthLayer: transpose must be finite.");
	transpose = CLAMP(p_semitones, -127.0f, 127.0f);
	emit_changed();
}

void SynthLayer::set_detune(float p_cents) {
	ERR_FAIL_COND_MSG(!Math::is_finite(p_cents), "SynthLayer: detune must be finite.");
	detune = CLAMP(p_cents, -1200.0f, 1200.0f);
	emit_changed();
}

void SynthLayer::set_volume_db(float p_db) {
	ERR_FAIL_COND_MSG(!Math::is_finite(p_db), "SynthLayer: volume_db must be finite.");
	const float db = CLAMP(p_db, MIN_VOLUME_DB, MAX_VOLUME_DB);
	// The lowest step is silence, which has no number in dB.
	volume->set_base_value(db > MIN_VOLUME_DB ? (float)std::pow(10.0, db / 20.0) : 0.0f);
}

float SynthLayer::get_volume_db() const {
	const float gain = volume->get_base_value();
	if (!(gain > 0.0f)) {
		return MIN_VOLUME_DB;
	}
	// Rounded, so that what was set reads and saves as it was.
	const double db = Math::snapped(20.0 * std::log10((double)gain), 0.0001);
	return (float)CLAMP(db, (double)MIN_VOLUME_DB, (double)MAX_VOLUME_DB);
}

void SynthLayer::set_enabled(bool p_enabled) {
	enabled = p_enabled;
	emit_changed();
}

} // namespace godot
