#include "modulation_effect.h"
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>

namespace godot {

void ModulationEffect::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_indexed_parameter", "index", "param"), &ModulationEffect::set_indexed_parameter);
	ClassDB::bind_method(D_METHOD("get_indexed_parameter", "index"), &ModulationEffect::get_indexed_parameter);
}

ModulationEffect::ModulationEffect() {
	ModulationEffect::set_sample_rate(sample_rate); // Sets the smoothing coefficient
}

void ModulationEffect::add_range_parameter(const char *p_name, float p_base, float p_min, float p_max) {
	Ref<ModulatedParameter> param = memnew(ModulatedParameter);
	param->set_base_value(p_base);
	param->set_mod_min(p_min);
	param->set_mod_max(p_max);
	set_parameter(p_name, param);
}

float ModulationEffect::param_value(const char *p_name, const Ref<SynthNoteContext> &p_context, float p_fallback) const {
	const Ref<ModulatedParameter> param = get_parameter(p_name);
	return param.is_valid() ? param->get_value(p_context) : p_fallback;
}

void ModulationEffect::param_range(const char *p_name, float p_fallback, float &r_low, float &r_high) const {
	const Ref<ModulatedParameter> param = get_parameter(p_name);
	if (param.is_null()) {
		r_low = r_high = p_fallback;
	} else if (param->get_mod_source().is_valid()) {
		r_low = param->get_mod_min();
		r_high = param->get_mod_max();
	} else {
		r_low = r_high = CLAMP(param->get_base_value(), param->get_mod_min(), param->get_mod_max());
	}
}

double ModulationEffect::advance_lfo(float p_rate) {
	const double phase = lfo_phase;
	// A rate that isn't finite holds the LFO: NaN would stay in the phase
	if (std::isfinite(p_rate)) {
		lfo_phase += static_cast<double>(MAX(0.0f, p_rate)) / sample_rate;
		lfo_phase -= std::floor(lfo_phase);
	}
	return phase;
}

float ModulationEffect::process_sample(float sample, const Ref<SynthNoteContext> &context) {
	if (context.is_null()) {
		return sample;
	}
	float frame[1] = { sample };
	process_frame(frame, 1, context);
	return frame[0];
}

void ModulationEffect::process_stereo(float &left, float &right, const Ref<SynthNoteContext> &context) {
	if (context.is_null()) {
		return;
	}
	float frame[2] = { left, right };
	process_frame(frame, 2, context);
	left = frame[0];
	right = frame[1];
}

void ModulationEffect::reset() {
	lfo_phase = 0.0;
}

void ModulationEffect::set_sample_rate(float p_sample_rate) {
	SynthAudioEffect::set_sample_rate(p_sample_rate);
	smoothing = 1.0f - std::exp(-1.0f / (0.01f * sample_rate));
}

Ref<SynthAudioEffect> ModulationEffect::copy_into(const Ref<ModulationEffect> &p_copy) const {
	const Dictionary params = get_parameters();
	const Array names = params.keys();
	for (int i = 0; i < names.size(); i++) {
		const String name = names[i];
		const Ref<ModulatedParameter> param = params[name];
		if (param.is_valid()) {
			p_copy->set_parameter(name, param->duplicate());
		}
	}
	p_copy->set_sample_rate(sample_rate);
	return p_copy;
}

void ModulationEffect::set_indexed_parameter(int p_index, const Ref<ModulatedParameter> &p_param) {
	int count = 0;
	const char *const *names = get_parameter_names(count);
	ERR_FAIL_INDEX(p_index, count);
	set_parameter(names[p_index], p_param);
}

Ref<ModulatedParameter> ModulationEffect::get_indexed_parameter(int p_index) const {
	int count = 0;
	const char *const *names = get_parameter_names(count);
	ERR_FAIL_INDEX_V(p_index, count, Ref<ModulatedParameter>());
	return get_parameter(names[p_index]);
}

} // namespace godot
