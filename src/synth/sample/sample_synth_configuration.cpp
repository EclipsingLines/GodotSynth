#include "sample_synth_configuration.h"
#include "../effects/effect_chain.h"
#include "../mod/adsr/adsr.h"
#include <godot_cpp/classes/engine.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/callable_method_pointer.hpp>
#include <godot_cpp/variant/utility_functions.hpp>
#include <mutex>

namespace godot {

namespace {
// Guards `data`, `decoded` and SampleData's cache: thumbnails and variations
// make engines on worker threads. Never taken on the audio thread.
std::mutex decode_mutex;
} // namespace

void SynthSampleConfiguration::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_sample", "sample"), &SynthSampleConfiguration::set_sample);
	ClassDB::bind_method(D_METHOD("get_sample"), &SynthSampleConfiguration::get_sample);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "sample", PROPERTY_HINT_RESOURCE_TYPE, "AudioStreamWAV"), "set_sample", "get_sample");

	ClassDB::bind_method(D_METHOD("set_root_note", "note"), &SynthSampleConfiguration::set_root_note);
	ClassDB::bind_method(D_METHOD("get_root_note"), &SynthSampleConfiguration::get_root_note);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "root_note", PROPERTY_HINT_RANGE, "0,127,1"), "set_root_note", "get_root_note");

	ClassDB::bind_method(D_METHOD("set_loop_mode", "mode"), &SynthSampleConfiguration::set_loop_mode);
	ClassDB::bind_method(D_METHOD("get_loop_mode"), &SynthSampleConfiguration::get_loop_mode);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "loop_mode", PROPERTY_HINT_ENUM, "From File,Off,Forward,Ping-Pong"), "set_loop_mode", "get_loop_mode");
	ClassDB::bind_method(D_METHOD("set_loop_begin", "frame"), &SynthSampleConfiguration::set_loop_begin);
	ClassDB::bind_method(D_METHOD("get_loop_begin"), &SynthSampleConfiguration::get_loop_begin);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "loop_begin", PROPERTY_HINT_RANGE, "0,100000,1,or_greater,suffix:frames"), "set_loop_begin", "get_loop_begin");
	ClassDB::bind_method(D_METHOD("set_loop_end", "frame"), &SynthSampleConfiguration::set_loop_end);
	ClassDB::bind_method(D_METHOD("get_loop_end"), &SynthSampleConfiguration::get_loop_end);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "loop_end", PROPERTY_HINT_RANGE, "0,100000,1,or_greater,suffix:frames"), "set_loop_end", "get_loop_end");

	ClassDB::bind_method(D_METHOD("set_reverse", "reverse"), &SynthSampleConfiguration::set_reverse);
	ClassDB::bind_method(D_METHOD("get_reverse"), &SynthSampleConfiguration::get_reverse);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "reverse"), "set_reverse", "get_reverse");
	ClassDB::bind_method(D_METHOD("set_one_shot", "one_shot"), &SynthSampleConfiguration::set_one_shot);
	ClassDB::bind_method(D_METHOD("get_one_shot"), &SynthSampleConfiguration::get_one_shot);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "one_shot"), "set_one_shot", "get_one_shot");

	ClassDB::bind_method(D_METHOD("set_base_value", "index", "value"), &SynthSampleConfiguration::set_base_value);
	ClassDB::bind_method(D_METHOD("get_base_value", "index"), &SynthSampleConfiguration::get_base_value);
	ClassDB::bind_method(D_METHOD("set_modulation", "index", "param"), &SynthSampleConfiguration::set_modulation);
	ClassDB::bind_method(D_METHOD("get_modulation", "index"), &SynthSampleConfiguration::get_modulation);
	// Base values come first: on load, the saved ModulatedParameter then wins.
	for (int i = 0; i < SAMPLE_PLAIN_PARAM_COUNT; i++) {
		ClassDB::add_property(get_class_static(),
				PropertyInfo(Variant::FLOAT, SAMPLE_PARAMS[i].name, PROPERTY_HINT_RANGE, SAMPLE_PARAMS[i].hint),
				"set_base_value", "get_base_value", i);
	}
	for (int i = 0; i < SAMPLE_PLAIN_PARAM_COUNT; i++) {
		ClassDB::add_property(get_class_static(),
				PropertyInfo(Variant::OBJECT, String(SAMPLE_PARAMS[i].name) + "_modulation", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
				"set_modulation", "get_modulation", i);
	}

	ADD_GROUP("Grains", "");
	ClassDB::bind_method(D_METHOD("set_granular", "granular"), &SynthSampleConfiguration::set_granular);
	ClassDB::bind_method(D_METHOD("get_granular"), &SynthSampleConfiguration::get_granular);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "granular"), "set_granular", "get_granular");
	for (int i = SAMPLE_PLAIN_PARAM_COUNT; i < SAMPLE_PARAM_COUNT; i++) {
		ClassDB::add_property(get_class_static(),
				PropertyInfo(Variant::FLOAT, SAMPLE_PARAMS[i].name, PROPERTY_HINT_RANGE, SAMPLE_PARAMS[i].hint),
				"set_base_value", "get_base_value", i);
	}
	for (int i = SAMPLE_PLAIN_PARAM_COUNT; i < SAMPLE_PARAM_COUNT; i++) {
		ClassDB::add_property(get_class_static(),
				PropertyInfo(Variant::OBJECT, String(SAMPLE_PARAMS[i].name) + "_modulation", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
				"set_modulation", "get_modulation", i);
	}
	ADD_GROUP("", "");

	ClassDB::bind_method(D_METHOD("set_effect_chain", "chain"), &SynthSampleConfiguration::set_voice_effect_chain);
	ClassDB::bind_method(D_METHOD("get_effect_chain"), &SynthSampleConfiguration::get_voice_effect_chain);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "effect_chain", PROPERTY_HINT_RESOURCE_TYPE, "EffectChain"), "set_effect_chain", "get_effect_chain");

	BIND_ENUM_CONSTANT(LOOP_FROM_FILE);
	BIND_ENUM_CONSTANT(LOOP_OFF);
	BIND_ENUM_CONSTANT(LOOP_FORWARD);
	BIND_ENUM_CONSTANT(LOOP_PINGPONG);
}

SynthSampleConfiguration::SynthSampleConfiguration() {
	// All of them from the start: AudioSynthPlayer.set_parameter() only keeps a
	// value in a parameter the configuration has.
	for (int i = 0; i < SAMPLE_PARAM_COUNT; i++) {
		set_parameter(SAMPLE_PARAMS[i].name, make_parameter(i, SAMPLE_PARAMS[i].def));
	}
	Ref<ADSR> envelope = memnew(ADSR);
	envelope->set_attack(0.001f);
	envelope->set_decay(0.1f);
	envelope->set_sustain(1.0f);
	envelope->set_release(0.05f);
	const Ref<ModulatedParameter> amplitude = get_parameter(SAMPLE_PARAMS[SAMPLE_AMPLITUDE].name);
	amplitude->set_mod_type(MODULATION_ABSOLUTE);
	amplitude->set_mod_amount(1.0f);
	amplitude->set_mod_source(envelope);
}

SynthSampleConfiguration::~SynthSampleConfiguration() {
}

void SynthSampleConfiguration::set_sample(const Ref<AudioStreamWAV> &p_sample) {
	const Callable changed = callable_mp(this, &SynthSampleConfiguration::on_sample_changed);
	if (sample.is_valid() && sample->is_connected("changed", changed)) {
		sample->disconnect("changed", changed);
	}
	sample = p_sample;
	if (sample.is_valid()) {
		sample->connect("changed", changed);
	}
	on_sample_changed();
}

void SynthSampleConfiguration::on_sample_changed() {
	{
		const std::lock_guard<std::mutex> lock(decode_mutex);
		data.reset();
		decoded = false;
	}
	emit_changed();
}

void SynthSampleConfiguration::set_root_note(int p_note) {
	root_note = CLAMP(p_note, 0, 127);
	emit_changed();
}

void SynthSampleConfiguration::set_loop_mode(LoopMode p_mode) {
	loop_mode = (LoopMode)CLAMP((int)p_mode, (int)LOOP_FROM_FILE, (int)LOOP_PINGPONG);
	emit_changed();
}

void SynthSampleConfiguration::set_loop_begin(int p_frame) {
	loop_begin = MAX(p_frame, 0);
	emit_changed();
}

void SynthSampleConfiguration::set_loop_end(int p_frame) {
	loop_end = MAX(p_frame, 0);
	emit_changed();
}

void SynthSampleConfiguration::set_reverse(bool p_reverse) {
	reverse = p_reverse;
	emit_changed();
}

void SynthSampleConfiguration::set_one_shot(bool p_one_shot) {
	one_shot = p_one_shot;
	emit_changed();
}

void SynthSampleConfiguration::set_granular(bool p_granular) {
	if (granular == p_granular) {
		return;
	}
	granular = p_granular;
	notify_property_list_changed();
	emit_changed();
}

void SynthSampleConfiguration::_validate_property(PropertyInfo &p_property) const {
	if (granular) {
		return;
	}
	for (int i = SAMPLE_PLAIN_PARAM_COUNT; i < SAMPLE_PARAM_COUNT; i++) {
		const String name = SAMPLE_PARAMS[i].name;
		if (p_property.name == StringName(name) || p_property.name == StringName(name + String("_modulation"))) {
			p_property.usage &= ~PROPERTY_USAGE_EDITOR;
		}
	}
}

Ref<ModulatedParameter> SynthSampleConfiguration::make_parameter(int p_index, float p_value) {
	Ref<ModulatedParameter> param = memnew(ModulatedParameter);
	param->set_mod_min(SAMPLE_PARAMS[p_index].min);
	param->set_mod_max(SAMPLE_PARAMS[p_index].max);
	param->set_base_value(p_value);
	return param;
}

void SynthSampleConfiguration::set_base_value(int p_index, float p_value) {
	ERR_FAIL_INDEX(p_index, SAMPLE_PARAM_COUNT);
	const Ref<ModulatedParameter> param = get_parameter(SAMPLE_PARAMS[p_index].name);
	if (param.is_valid()) {
		param->set_base_value(p_value);
	} else {
		set_parameter(SAMPLE_PARAMS[p_index].name, make_parameter(p_index, p_value));
	}
}

float SynthSampleConfiguration::get_base_value(int p_index) const {
	ERR_FAIL_INDEX_V(p_index, SAMPLE_PARAM_COUNT, 0.0f);
	const Ref<ModulatedParameter> param = get_parameter(SAMPLE_PARAMS[p_index].name);
	return param.is_valid() ? param->get_base_value() : SAMPLE_PARAMS[p_index].def;
}

void SynthSampleConfiguration::set_modulation(int p_index, const Ref<ModulatedParameter> &p_param) {
	ERR_FAIL_INDEX(p_index, SAMPLE_PARAM_COUNT);
	if (p_param.is_valid()) {
		set_parameter(SAMPLE_PARAMS[p_index].name, p_param);
	}
}

Ref<ModulatedParameter> SynthSampleConfiguration::get_modulation(int p_index) const {
	ERR_FAIL_INDEX_V(p_index, SAMPLE_PARAM_COUNT, Ref<ModulatedParameter>());
	return get_parameter(SAMPLE_PARAMS[p_index].name);
}

Ref<AudioStreamGeneratorEngine> SynthSampleConfiguration::create_engine() const {
	const std::lock_guard<std::mutex> lock(decode_mutex);
	if (!decoded) {
		decoded = true;
		data = SampleData::decode(sample);
		// Once per sample. A new sound in the editor has none yet: no warning.
		if (!data && sample.is_valid()) {
			const String path = sample->get_path();
			WARN_PRINT("SynthSampleConfiguration: the sample " + (path.is_empty() ? String("(not saved)") : path) + " is empty or cannot be read. Its notes are silent.");
		} else if (!data && !Engine::get_singleton()->is_editor_hint()) {
			WARN_PRINT("SynthSampleConfiguration: no sample is set. Its notes are silent.");
		}
	}

	SynthSampleEngine::Settings settings;
	settings.data = data;
	settings.root_note = root_note;
	settings.loop_mode = (SynthSampleEngine::LoopMode)loop_mode;
	settings.loop_begin = loop_begin;
	settings.loop_end = loop_end;
	settings.reverse = reverse;
	settings.one_shot = one_shot;
	settings.granular = granular;
	if (sample.is_valid()) {
		if (sample->get_mix_rate() > 0) {
			settings.file_rate = sample->get_mix_rate();
		}
		settings.file_loop = sample->get_loop_mode();
		settings.file_loop_begin = sample->get_loop_begin();
		settings.file_loop_end = sample->get_loop_end();
	}

	if (granular && data) {
		data->prepare_coarse(SampleData::coarse_level(settings.file_rate));
	}

	Ref<SynthSampleEngine> engine = memnew(SynthSampleEngine);
	engine->set_settings(settings);
	engine->set_mod_update_rate(get_mod_update_rate());
	engine->set_reset_phase_on_note(get_reset_phase_on_note());

	// Every parameter exists on the engine, so controls like "start" resolve.
	for (int i = 0; i < SAMPLE_PARAM_COUNT; i++) {
		const Ref<ModulatedParameter> param = get_parameter(SAMPLE_PARAMS[i].name);
		engine->set_parameter(SAMPLE_PARAMS[i].name, param.is_valid() ? param->duplicate() : make_parameter(i, SAMPLE_PARAMS[i].def));
	}
	// On every voice, so that a note can set it as a control.
	Ref<ModulatedParameter> seed = memnew(ModulatedParameter);
	seed->set_mod_max(16777215.0f);
	engine->set_parameter("seed", seed);
	if (get_effect_chain().is_valid()) {
		engine->set_effect_chain(get_effect_chain()->duplicate());
	}
	return engine;
}

} // namespace godot
