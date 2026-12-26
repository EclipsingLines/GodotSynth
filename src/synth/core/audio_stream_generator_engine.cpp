#include "audio_stream_generator_engine.h"
#include "../effects/effect_chain.h"
#include "modulated_parameter.h"
#include "synth_note_context.h"
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {

void AudioStreamGeneratorEngine::_bind_methods() {
	ClassDB::bind_method(D_METHOD("process_block", "buffer", "context"), &AudioStreamGeneratorEngine::process_block);
	ClassDB::bind_method(D_METHOD("reset"), &AudioStreamGeneratorEngine::reset);
	// Not Resource.duplicate(), which copies properties only: the engine's own.
	ClassDB::bind_method(D_METHOD("duplicate_engine"), &AudioStreamGeneratorEngine::duplicate);
	ClassDB::bind_method(D_METHOD("resolve_parameter", "name"), &AudioStreamGeneratorEngine::resolve_parameter);

	ClassDB::bind_method(D_METHOD("set_sample_rate", "sample_rate"), &AudioStreamGeneratorEngine::set_sample_rate);
	ClassDB::bind_method(D_METHOD("get_sample_rate"), &AudioStreamGeneratorEngine::get_sample_rate);

	ClassDB::bind_method(D_METHOD("set_effect_chain", "chain"), &AudioStreamGeneratorEngine::set_effect_chain);
	ClassDB::bind_method(D_METHOD("get_effect_chain"), &AudioStreamGeneratorEngine::get_effect_chain);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "effect_chain", PROPERTY_HINT_RESOURCE_TYPE, "EffectChain"),
			"set_effect_chain", "get_effect_chain");

	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "sample_rate"), "set_sample_rate", "get_sample_rate");
}

AudioStreamGeneratorEngine::AudioStreamGeneratorEngine() {
	effect_chain = Ref<EffectChain>();
}

AudioStreamGeneratorEngine::~AudioStreamGeneratorEngine() {
}

PackedFloat32Array AudioStreamGeneratorEngine::process_block(int buffer_size, const Ref<SynthNoteContext> &context, const bool &use_fast_pitch) {
	// Create a new buffer filled with silence
	PackedFloat32Array output_buffer;
	output_buffer.resize(buffer_size);
	for (int i = 0; i < buffer_size; i++) {
		output_buffer[i] = 0.0f;
	}
	return output_buffer;
}

void AudioStreamGeneratorEngine::render(float *out, int frames, const Ref<SynthNoteContext> &context, bool use_fast_pitch) {
	PackedFloat32Array block = process_block(frames, context, use_fast_pitch);
	const float *src = block.ptr();
	const int count = MIN(frames, (int)block.size());
	for (int i = 0; i < count; i++) {
		out[i] = src[i];
	}
	for (int i = count; i < frames; i++) {
		out[i] = 0.0f;
	}
}

void AudioStreamGeneratorEngine::render_stereo(float *left, float *right, int frames, const Ref<SynthNoteContext> &context, bool use_fast_pitch) {
	render(left, frames, context, use_fast_pitch);
	std::copy(left, left + frames, right);
}

void AudioStreamGeneratorEngine::prepare_voice_chain() {
	if (!is_stereo() || effect_chain.is_null()) {
		return;
	}
	effect_chain->prepare_stereo();
	// As in set_effect_chain(): the right-hand copies look their names up here.
	Ref<SynthNoteContext> warmup;
	warmup.instantiate();
	float left = 0.0f;
	float right = 0.0f;
	effect_chain->process_stereo(left, right, warmup);
	effect_chain->reset();
}

void AudioStreamGeneratorEngine::set_effect_chain(const Ref<EffectChain> &p_chain) {
	effect_chain = p_chain;

	// Reset the effect chain when it's set
	if (effect_chain.is_valid()) {
		effect_chain->set_sample_rate(sample_rate);

		// Main thread: run one silent sample and the tail query so each
		// effect's first parameter lookups (which allocate once) happen here
		// and not on the audio thread, then clear what that sample left behind.
		Ref<SynthNoteContext> warmup;
		warmup.instantiate();
		effect_chain->process_sample(0.0f, warmup);
		effect_chain->get_tail_length();
		effect_chain->get_echo_gap();

		effect_chain->reset();
		prepare_voice_chain();
	}
}

Ref<EffectChain> AudioStreamGeneratorEngine::get_effect_chain() const {
	return effect_chain;
}

void AudioStreamGeneratorEngine::reset() {
	// Base implementation does nothing

	// Reset effect chain if available
	if (effect_chain.is_valid()) {
		effect_chain->reset();
	}
}

void AudioStreamGeneratorEngine::reset_realtime() {
	if (effect_chain.is_valid()) {
		effect_chain->reset_realtime();
	}
}

EffectChain::Levels AudioStreamGeneratorEngine::take_effect_levels() {
	return effect_chain.is_valid() ? effect_chain.ptr()->take_levels() : EffectChain::Levels();
}

void AudioStreamGeneratorEngine::note_takeover() {
	for (const Ref<ModulatedParameter> &param : note_start_params) {
		param->end_note_values();
	}
	if (effect_chain.is_valid()) {
		effect_chain->note_takeover();
	}
}

void AudioStreamGeneratorEngine::note_start() {
	set_glide(0.0f, 0.0f);
	for (const Ref<ModulatedParameter> &param : note_start_params) {
		param->reset_mod_source();
	}
	if (effect_chain.is_valid()) {
		effect_chain->note_start();
	}
}

void AudioStreamGeneratorEngine::refresh_note_start_params(const Dictionary &p_parameters) {
	note_start_params.clear();
	seed_parameter = nullptr;
	if (p_parameters.has("seed")) {
		const Ref<ModulatedParameter> seed = p_parameters["seed"];
		seed_parameter = seed.ptr();
	}
	const Array values = p_parameters.values();
	for (int i = 0; i < values.size(); i++) {
		Ref<ModulatedParameter> param = values[i];
		if (param.is_valid()) {
			note_start_params.push_back(param);
		}
	}
}

void AudioStreamGeneratorEngine::set_sample_rate(float p_sample_rate) {
	if (p_sample_rate <= 0.0f) {
		return;
	}
	sample_rate = p_sample_rate;
	if (effect_chain.is_valid()) {
		effect_chain->set_sample_rate(sample_rate);
		// The right-hand copies were made anew.
		prepare_voice_chain();
	}
}

float AudioStreamGeneratorEngine::get_sample_rate() const {
	return sample_rate;
}

void AudioStreamGeneratorEngine::set_parameter(const String &name, const Ref<ModulatedParameter> &param) {
	parameters[name] = param;
	refresh_note_start_params(parameters);
}

Ref<ModulatedParameter> AudioStreamGeneratorEngine::get_parameter(const String &name) const {
	if (parameters.has(name)) {
		return parameters[name];
	}
	return Ref<ModulatedParameter>();
}

Ref<ModulatedParameter> AudioStreamGeneratorEngine::resolve_parameter(const String &p_name) const {
	Ref<ModulatedParameter> param = get_parameter(p_name);
	if (param.is_valid()) {
		return param;
	}
	return resolve_effect_parameter(effect_chain, p_name);
}

SynthTarget AudioStreamGeneratorEngine::resolve_target_in(const ParameterLookup &p_find, const String &p_name) {
	SynthTarget target;
	target.parameter = p_find(p_name);
	if (target.parameter.is_valid()) {
		target.value = target.parameter->base_slot();
		return target;
	}
	if (p_name.ends_with(".amount")) {
		target.parameter = p_find(p_name.trim_suffix(".amount"));
		if (target.parameter.is_valid() && target.parameter->get_mod_source_ptr() != nullptr) {
			target.value = target.parameter->amount_slot();
			target.note_scoped = true;
		}
		return target;
	}
	if (p_name.ends_with(".note")) {
		target.parameter = p_find(p_name.trim_suffix(".note"));
		if (target.parameter.is_valid()) {
			target.value = target.parameter->base_slot();
			target.note_scoped = true;
		}
		return target;
	}
	const int at = p_name.rfind(".source.");
	if (at <= 0) {
		return target;
	}
	target.parameter = p_find(p_name.left(at));
	if (target.parameter.is_null()) {
		return target;
	}
	target.source = target.parameter->get_mod_source();
	SynthSourceField field;
	if (target.source.is_valid() && target.source->find_field(p_name.substr(at + 8), field)) {
		target.value = field.value;
		target.mark = field.mark;
		target.lo = field.lo;
		target.hi = field.hi;
		target.next_note_only = field.next_note_only;
		target.note_scoped = true;
	}
	return target;
}

String AudioStreamGeneratorEngine::describe_unknown_in(const ParameterLookup &p_find, const String &p_name) {
	String base = p_name.trim_suffix(".amount");
	const int at = p_name.rfind(".source.");
	if (at > 0) {
		base = p_name.left(at);
	}
	if (base == p_name) {
		return "no parameter '" + p_name + "'";
	}
	const Ref<ModulatedParameter> parameter = p_find(base);
	if (parameter.is_null()) {
		return "no parameter '" + base + "'";
	}
	const Ref<ModulationSource> source = parameter->get_mod_source();
	if (source.is_null()) {
		return "'" + base + "' has no modulation source";
	}
	return "the " + source->get_class() + " of '" + base + "' has no field '" + p_name.substr(at + 8) + "', its fields are " + source->get_field_names();
}

SynthTarget AudioStreamGeneratorEngine::resolve_target(const String &p_name) const {
	SynthTarget target = resolve_target_in([this](const String &p_param) { return resolve_parameter(p_param); }, p_name);
	int index = 0;
	String param_name;
	if (target.is_valid() && effect_chain.is_valid() && parse_effect_name(p_name, index, param_name)) {
		// The right side of a stereo voice goes by its own copy of the effect.
		const Ref<SynthAudioEffect> right = effect_chain->get_right_copy(index);
		if (right.is_valid()) {
			target.add_twin(resolve_target_in([&right](const String &p_param) { return right->get_parameter(p_param); }, param_name));
		}
	}
	return target;
}

String AudioStreamGeneratorEngine::describe_unknown(const String &p_name) const {
	return describe_unknown_in([this](const String &p_param) { return resolve_parameter(p_param); }, p_name);
}

Ref<ModulatedParameter> AudioStreamGeneratorEngine::resolve_effect_parameter(const Ref<EffectChain> &p_chain, const String &p_name) {
	if (p_chain.is_null()) {
		return Ref<ModulatedParameter>();
	}

	int index = 0;
	String param_name;
	if (!parse_effect_name(p_name, index, param_name)) {
		return Ref<ModulatedParameter>();
	}
	TypedArray<SynthAudioEffect> effects = p_chain->get_effects();
	if (index < 0 || index >= effects.size()) {
		return Ref<ModulatedParameter>();
	}
	Ref<SynthAudioEffect> effect = effects[index];
	if (effect.is_null()) {
		return Ref<ModulatedParameter>();
	}
	return effect->get_parameter(param_name);
}

bool AudioStreamGeneratorEngine::parse_effect_name(const String &p_name, int &r_index, String &r_param) {
	if (!p_name.begins_with("fx")) {
		return false;
	}
	const int dot = p_name.find(".");
	if (dot < 0) {
		return false;
	}

	const String digits = p_name.substr(2, dot - 2);
	if (digits.length() < 1 || digits.length() > 3) {
		return false;
	}
	for (int i = 0; i < digits.length(); i++) {
		const char32_t c = digits[i];
		if (c < '0' || c > '9') {
			return false;
		}
	}

	const String param = p_name.substr(dot + 1);
	if (param.is_empty()) {
		return false;
	}

	r_index = digits.to_int();
	r_param = param;
	return true;
}

bool AudioStreamGeneratorEngine::parse_master_name(const String &p_name, String &r_effect_name) {
	if (!p_name.begins_with("master.")) {
		return false;
	}
	r_effect_name = p_name.substr(7);
	return true;
}

Ref<AudioStreamGeneratorEngine> AudioStreamGeneratorEngine::duplicate() const {
	// Base implementation - to be overridden by derived classes
	return nullptr;
}

void AudioStreamGeneratorEngine::set_tempo(double p_bpm) {
	if (effect_chain.is_valid()) {
		effect_chain->set_tempo(p_bpm);
	}
}

float AudioStreamGeneratorEngine::get_tail_length() const {
	return effect_chain.is_valid() ? effect_chain->get_tail_length() : 0.0f;
}

float AudioStreamGeneratorEngine::get_echo_sum(bool &r_muting) const {
	r_muting = false;
	return effect_chain.is_valid() ? effect_chain->get_echo_sum(r_muting) : 0.0f;
}

Dictionary AudioStreamGeneratorEngine::get_parameters() const {
	return parameters;
}

} // namespace godot
