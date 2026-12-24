#include "synth_random_mod_source.h"
#include "../../core/synth_note_context.h"
#include <cfloat>
#include <cmath>
#include <godot_cpp/core/class_db.hpp>

namespace godot {

namespace {

// splitmix64: neighbouring inputs give unrelated numbers.
uint64_t mix(uint64_t p_value) {
	p_value += 0x9e3779b97f4a7c15ull;
	p_value = (p_value ^ (p_value >> 30)) * 0xbf58476d1ce4e5b9ull;
	p_value = (p_value ^ (p_value >> 27)) * 0x94d049bb133111ebull;
	return p_value ^ (p_value >> 31);
}

// 0 to 1
float number(uint64_t p_key, int64_t p_index) {
	return (float)(mix(p_key + (uint64_t)p_index) >> 40) * (1.0f / 16777216.0f);
}

} // namespace

void SynthRandomModSource::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_rate", "values_per_second"), &SynthRandomModSource::set_rate);
	ClassDB::bind_method(D_METHOD("get_rate"), &SynthRandomModSource::get_rate);
	ClassDB::bind_method(D_METHOD("set_smooth", "smooth"), &SynthRandomModSource::set_smooth);
	ClassDB::bind_method(D_METHOD("get_smooth"), &SynthRandomModSource::get_smooth);
	ClassDB::bind_method(D_METHOD("set_min_value", "value"), &SynthRandomModSource::set_min_value);
	ClassDB::bind_method(D_METHOD("get_min_value"), &SynthRandomModSource::get_min_value);
	ClassDB::bind_method(D_METHOD("set_max_value", "value"), &SynthRandomModSource::set_max_value);
	ClassDB::bind_method(D_METHOD("get_max_value"), &SynthRandomModSource::get_max_value);
	ClassDB::bind_method(D_METHOD("set_seed", "seed"), &SynthRandomModSource::set_seed);
	ClassDB::bind_method(D_METHOD("get_seed"), &SynthRandomModSource::get_seed);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "rate", PROPERTY_HINT_RANGE, "0,50,0.01,or_greater,suffix:Hz"), "set_rate", "get_rate");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "smooth"), "set_smooth", "get_smooth");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "min_value", PROPERTY_HINT_RANGE, "-1,1,0.01,or_less,or_greater"), "set_min_value", "get_min_value");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "max_value", PROPERTY_HINT_RANGE, "-1,1,0.01,or_less,or_greater"), "set_max_value", "get_max_value");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "seed", PROPERTY_HINT_RANGE, "0,1000,1,or_greater"), "set_seed", "get_seed");
}

float SynthRandomModSource::get_value(const Ref<SynthNoteContext> &context) const {
	if (context.is_null()) {
		return 0.0f;
	}
	const double position = place.at(context->get_note_time(), rate.value);
	const int64_t index = (int64_t)position;
	// A source with a seed is the same on every note. Without one, a note that
	// was sent with a "seed" control repeats, and any other note has its own.
	const uint64_t note = context->note_seed != 0 ? (1ull << 63) | context->note_seed : (uint64_t)(context->value_id != 0 ? context->value_id : context->get_voice_id());
	const uint64_t key = seed != 0 ? mix(mix((uint64_t)seed)) : mix(note);
	float value = number(key, index);
	if (smooth) {
		const float t = (float)(position - (double)index);
		value += (number(key, index + 1) - value) * (t * t * (3.0f - 2.0f * t));
	}
	return min_value.value * (1.0f - value) + max_value.value * value; // No overflow
}

Ref<ModulationSource> SynthRandomModSource::duplicate() const {
	Ref<SynthRandomModSource> copy;
	copy.instantiate();
	copy->rate.set(rate.shared);
	copy->min_value.set(min_value.shared);
	copy->max_value.set(max_value.shared);
	copy->smooth = smooth;
	copy->seed = seed;
	return copy;
}

void SynthRandomModSource::set_rate(float p_rate) {
	// Written so that NaN lands on 0.
	rate.set(p_rate > 0.0f ? MIN(p_rate, 1000.0f) : 0.0f);
	emit_changed();
}

void SynthRandomModSource::set_smooth(bool p_smooth) {
	smooth = p_smooth;
	emit_changed();
}

void SynthRandomModSource::set_min_value(float p_min) {
	min_value.set(std::isfinite(p_min) ? p_min : 0.0f);
	emit_changed();
}

void SynthRandomModSource::set_max_value(float p_max) {
	max_value.set(std::isfinite(p_max) ? p_max : 0.0f);
	emit_changed();
}

void SynthRandomModSource::set_seed(int64_t p_seed) {
	seed = p_seed;
	emit_changed();
}

void SynthRandomModSource::end_note_values() {
	rate.end_note();
	min_value.end_note();
	max_value.end_note();
}

bool SynthRandomModSource::find_field(const String &p_name, SynthSourceField &r_field) {
	r_field = SynthSourceField();
	r_field.lo = -FLT_MAX;
	r_field.hi = FLT_MAX;
	if (p_name == "rate") {
		r_field.value = &rate;
		r_field.lo = 0.0f;
		r_field.hi = 1000.0f;
	} else if (p_name == "min_value") {
		r_field.value = &min_value;
	} else if (p_name == "max_value") {
		r_field.value = &max_value;
	}
	return r_field.value != nullptr;
}

} // namespace godot
