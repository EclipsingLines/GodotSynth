#include "synth_configuration.h"
#include "audio_stream_generator_engine.h"
#include "modulated_parameter.h"
#include "output_stage.h"
#include <godot_cpp/classes/audio_server.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/callable_method_pointer.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {

void SynthConfiguration::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_parameter", "name", "param"), &SynthConfiguration::set_parameter);
	ClassDB::bind_method(D_METHOD("get_parameter", "name"), &SynthConfiguration::get_parameter);
	ClassDB::bind_method(D_METHOD("get_parameters"), &SynthConfiguration::get_parameters);

	ClassDB::bind_method(D_METHOD("set_output_bus", "bus"), &SynthConfiguration::set_output_bus);
	ClassDB::bind_method(D_METHOD("get_output_bus"), &SynthConfiguration::get_output_bus);

	ClassDB::bind_method(D_METHOD("set_mod_update_rate", "rate"), &SynthConfiguration::set_mod_update_rate);
	ClassDB::bind_method(D_METHOD("get_mod_update_rate"), &SynthConfiguration::get_mod_update_rate);

	ClassDB::bind_method(D_METHOD("set_reset_phase_on_note", "enabled"), &SynthConfiguration::set_reset_phase_on_note);
	ClassDB::bind_method(D_METHOD("get_reset_phase_on_note"), &SynthConfiguration::get_reset_phase_on_note);

	ClassDB::bind_method(D_METHOD("create_engine"), &SynthConfiguration::create_engine);

	ADD_GROUP("Voice", "");
	ClassDB::bind_method(D_METHOD("set_voice_mode", "mode"), &SynthConfiguration::set_voice_mode);
	ClassDB::bind_method(D_METHOD("get_voice_mode"), &SynthConfiguration::get_voice_mode);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "voice_mode", PROPERTY_HINT_ENUM, "Poly,Mono,Legato"), "set_voice_mode", "get_voice_mode");
	ClassDB::bind_method(D_METHOD("set_glide_time", "seconds"), &SynthConfiguration::set_glide_time);
	ClassDB::bind_method(D_METHOD("get_glide_time"), &SynthConfiguration::get_glide_time);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "glide_time", PROPERTY_HINT_RANGE, "0,2,0.001,or_greater,suffix:s"), "set_glide_time", "get_glide_time");
	ClassDB::bind_method(D_METHOD("set_glide_mode", "mode"), &SynthConfiguration::set_glide_mode);
	ClassDB::bind_method(D_METHOD("get_glide_mode"), &SynthConfiguration::get_glide_mode);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "glide_mode", PROPERTY_HINT_ENUM, "Overlap,Always"), "set_glide_mode", "get_glide_mode");
	BIND_ENUM_CONSTANT(VOICE_POLY);
	BIND_ENUM_CONSTANT(VOICE_MONO);
	BIND_ENUM_CONSTANT(VOICE_LEGATO);
	BIND_ENUM_CONSTANT(GLIDE_OVERLAP);
	BIND_ENUM_CONSTANT(GLIDE_ALWAYS);
	// Ends the group.
	ADD_GROUP("", "");

	ADD_GROUP("Note Variation", "vary_");
	ClassDB::bind_method(D_METHOD("set_vary_pitch", "cents"), &SynthConfiguration::set_vary_pitch);
	ClassDB::bind_method(D_METHOD("get_vary_pitch"), &SynthConfiguration::get_vary_pitch);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "vary_pitch", PROPERTY_HINT_RANGE, "0,100,0.1,or_greater,suffix:cents"), "set_vary_pitch", "get_vary_pitch");
	ClassDB::bind_method(D_METHOD("set_vary_volume", "db"), &SynthConfiguration::set_vary_volume);
	ClassDB::bind_method(D_METHOD("get_vary_volume"), &SynthConfiguration::get_vary_volume);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "vary_volume", PROPERTY_HINT_RANGE, "0,12,0.1,suffix:dB"), "set_vary_volume", "get_vary_volume");
	ClassDB::bind_method(D_METHOD("set_vary_tone", "octaves"), &SynthConfiguration::set_vary_tone);
	ClassDB::bind_method(D_METHOD("get_vary_tone"), &SynthConfiguration::get_vary_tone);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "vary_tone", PROPERTY_HINT_RANGE, "0,2,0.01,suffix:oct"), "set_vary_tone", "get_vary_tone");
	ADD_GROUP("", "");

	ClassDB::bind_method(D_METHOD("set_master_effect_chain", "chain"), &SynthConfiguration::set_master_effect_chain);
	ClassDB::bind_method(D_METHOD("get_master_effect_chain"), &SynthConfiguration::get_master_effect_chain);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "master_effect_chain", PROPERTY_HINT_RESOURCE_TYPE, "EffectChain"), "set_master_effect_chain", "get_master_effect_chain");

	ClassDB::bind_method(D_METHOD("set_macros", "macros"), &SynthConfiguration::set_macros);
	ClassDB::bind_method(D_METHOD("get_macros"), &SynthConfiguration::get_macros);
	ADD_PROPERTY(PropertyInfo(Variant::ARRAY, "macros", PROPERTY_HINT_TYPE_STRING, String::num(Variant::OBJECT) + "/" + String::num(PROPERTY_HINT_RESOURCE_TYPE) + ":SynthMacro"), "set_macros", "get_macros");

	ADD_PROPERTY(PropertyInfo(Variant::STRING, "output_bus", PROPERTY_HINT_ENUM, ""), "set_output_bus", "get_output_bus");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "mod_update_rate", PROPERTY_HINT_ENUM, "1:1,2:2,4:4,8:8,16:16"), "set_mod_update_rate", "get_mod_update_rate");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "reset_phase_on_note"), "set_reset_phase_on_note", "get_reset_phase_on_note");

	ClassDB::bind_method(D_METHOD("set_soft_clip", "enabled"), &SynthConfiguration::set_soft_clip);
	ClassDB::bind_method(D_METHOD("get_soft_clip"), &SynthConfiguration::get_soft_clip);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "soft_clip"), "set_soft_clip", "get_soft_clip");

	ClassDB::bind_method(D_METHOD("set_headroom_db", "db"), &SynthConfiguration::set_headroom_db);
	ClassDB::bind_method(D_METHOD("get_headroom_db"), &SynthConfiguration::get_headroom_db);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "headroom_db", PROPERTY_HINT_RANGE, "0,24,0.1,suffix:dB"), "set_headroom_db", "get_headroom_db");

	ADD_PROPERTY(PropertyInfo(Variant::DICTIONARY, "parameters", PROPERTY_HINT_NONE, "", PROPERTY_USAGE_STORAGE), "", "get_parameters");
}

SynthConfiguration::SynthConfiguration() {
	// Connect to AudioServer signals to update bus options when they change
	AudioServer::get_singleton()->connect("bus_layout_changed", Callable(this, "notify_property_list_changed"));
	AudioServer::get_singleton()->connect("bus_renamed", Callable(this, "notify_property_list_changed").unbind(3));
}

SynthConfiguration::~SynthConfiguration() {
	// Disconnect from AudioServer signals
	if (AudioServer::get_singleton()) {
		AudioServer::get_singleton()->disconnect("bus_layout_changed", Callable(this, "notify_property_list_changed"));
		AudioServer::get_singleton()->disconnect("bus_renamed", Callable(this, "notify_property_list_changed").unbind(3));
	}
}

void SynthConfiguration::set_parameter(const String &p_name, const Ref<ModulatedParameter> &p_param) {
	parameters[p_name] = p_param;
}

Ref<ModulatedParameter> SynthConfiguration::get_parameter(const String &p_name) const {
	ensure_parameters();
	if (parameters.has(p_name)) {
		return parameters[p_name];
	}
	return Ref<ModulatedParameter>();
}

Dictionary SynthConfiguration::get_parameters() const {
	ensure_parameters();
	return parameters;
}

Ref<ModulatedParameter> SynthConfiguration::resolve_sound_parameter(const String &p_name) {
	const Ref<ModulatedParameter> param = get_parameter(p_name);
	return param.is_valid() ? param : AudioStreamGeneratorEngine::resolve_effect_parameter(effect_chain, p_name);
}

void SynthConfiguration::set_effect_chain(const Ref<EffectChain> &p_chain) {
	effect_chain = p_chain;
}

Ref<EffectChain> SynthConfiguration::get_effect_chain() const {
	return effect_chain;
}

void SynthConfiguration::set_master_effect_chain(const Ref<EffectChain> &p_chain) {
	master_effect_chain = p_chain;
	emit_changed();
}

Ref<EffectChain> SynthConfiguration::get_master_effect_chain() const {
	return master_effect_chain;
}

void SynthConfiguration::set_macros(const TypedArray<SynthMacro> &p_macros) {
	const Callable on_changed = callable_mp(this, &SynthConfiguration::on_macro_changed);
	for (int i = 0; i < macros.size(); i++) {
		const Ref<SynthMacro> macro = macros[i];
		if (macro.is_valid() && macro->is_connected("changed", on_changed)) {
			macro->disconnect("changed", on_changed);
		}
	}
	macros = p_macros;
	for (int i = 0; i < macros.size(); i++) {
		const Ref<SynthMacro> macro = macros[i];
		if (macro.is_valid() && !macro->is_connected("changed", on_changed)) {
			macro->connect("changed", on_changed);
		}
	}
	emit_changed();
}

void SynthConfiguration::set_output_bus(const String &p_bus) {
	output_bus = p_bus;
	notify_property_list_changed();
}

String SynthConfiguration::get_output_bus() const {
	return output_bus;
}

void SynthConfiguration::set_mod_update_rate(int p_rate) {
	mod_update_rate = p_rate;
}

int SynthConfiguration::get_mod_update_rate() const {
	return mod_update_rate;
}

void SynthConfiguration::set_soft_clip(bool p_enabled) {
	soft_clip = p_enabled;
	emit_changed();
}

bool SynthConfiguration::get_soft_clip() const {
	return soft_clip;
}

void SynthConfiguration::set_headroom_db(float p_db) {
	ERR_FAIL_COND_MSG(!Math::is_finite(p_db), "SynthConfiguration: headroom_db must be finite.");
	headroom_db = CLAMP(p_db, 0.0f, OutputStage::MAX_HEADROOM_DB);
	emit_changed();
}

float SynthConfiguration::get_headroom_db() const {
	return headroom_db;
}

void SynthConfiguration::set_reset_phase_on_note(bool p_enabled) {
	reset_phase_on_note = p_enabled;
	emit_changed();
}

bool SynthConfiguration::get_reset_phase_on_note() const {
	return reset_phase_on_note;
}

void SynthConfiguration::set_vary_pitch(float p_cents) {
	ERR_FAIL_COND_MSG(!Math::is_finite(p_cents), "SynthConfiguration: vary_pitch must be finite.");
	vary_pitch = CLAMP(p_cents, 0.0f, MAX_VARY_PITCH);
	emit_changed();
}

void SynthConfiguration::set_vary_volume(float p_db) {
	ERR_FAIL_COND_MSG(!Math::is_finite(p_db), "SynthConfiguration: vary_volume must be finite.");
	vary_volume = CLAMP(p_db, 0.0f, MAX_VARY_VOLUME);
	emit_changed();
}

void SynthConfiguration::set_vary_tone(float p_octaves) {
	ERR_FAIL_COND_MSG(!Math::is_finite(p_octaves), "SynthConfiguration: vary_tone must be finite.");
	vary_tone = CLAMP(p_octaves, 0.0f, MAX_VARY_TONE);
	emit_changed();
}

void SynthConfiguration::set_voice_mode(VoiceMode p_mode) {
	ERR_FAIL_INDEX_MSG((int)p_mode, 3, "SynthConfiguration: unknown voice_mode.");
	voice_mode = p_mode;
	emit_changed();
}

void SynthConfiguration::set_glide_time(float p_seconds) {
	ERR_FAIL_COND_MSG(!Math::is_finite(p_seconds), "SynthConfiguration: glide_time must be finite.");
	glide_time = MAX(p_seconds, 0.0f);
	emit_changed();
}

void SynthConfiguration::set_glide_mode(GlideMode p_mode) {
	ERR_FAIL_INDEX_MSG((int)p_mode, 2, "SynthConfiguration: unknown glide_mode.");
	glide_mode = p_mode;
	emit_changed();
}

Ref<AudioStreamGeneratorEngine> SynthConfiguration::create_engine() const {
	// Base implementation returns null - to be overridden by derived classes
	return Ref<AudioStreamGeneratorEngine>();
}

void SynthConfiguration::_validate_property(PropertyInfo &property) const {
	if (property.name == StringName("output_bus")) {
		String options;
		for (int i = 0; i < AudioServer::get_singleton()->get_bus_count(); i++) {
			if (i > 0) {
				options += ",";
			}
			String name = AudioServer::get_singleton()->get_bus_name(i);
			options += name;
		}
		property.hint_string = options;
	}
}

} // namespace godot
