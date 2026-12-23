#include "articulation_mod_source.h"
#include "../../core/synth_note_context.h"
#include <cfloat>
#include <godot_cpp/core/class_db.hpp>

namespace godot {

void ArticulationModSource::_bind_methods() {
	ClassDB::bind_method(D_METHOD("get_value", "context"), &ArticulationModSource::get_value);

	ClassDB::bind_method(D_METHOD("set_min_value", "min"), &ArticulationModSource::set_min_value);
	ClassDB::bind_method(D_METHOD("get_min_value"), &ArticulationModSource::get_min_value);

	ClassDB::bind_method(D_METHOD("set_max_value", "max"), &ArticulationModSource::set_max_value);
	ClassDB::bind_method(D_METHOD("get_max_value"), &ArticulationModSource::get_max_value);

	ClassDB::bind_method(D_METHOD("set_bipolar", "bipolar"), &ArticulationModSource::set_bipolar);
	ClassDB::bind_method(D_METHOD("get_bipolar"), &ArticulationModSource::get_bipolar);

	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "min_value"), "set_min_value", "get_min_value");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "max_value"), "set_max_value", "get_max_value");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "bipolar"), "set_bipolar", "get_bipolar");
}
void ArticulationModSource::reset() {
	end_note_values();
}

ArticulationModSource::ArticulationModSource() {
	min_value.set(0.0f);
	max_value.set(1.0f);
	bipolar = false;
}
ArticulationModSource::~ArticulationModSource() {
}

float ArticulationModSource::get_value(const Ref<SynthNoteContext> &context) const {
	ERR_FAIL_COND_V(context.is_null(), 1.0f);
	const float articulation = context->get_articulation();

	// The same mapping as VelocityModSource. Not clamped: at the default range
	// the articulation comes through as it is, whatever the script sets.
	if (bipolar) {
		// Articulation 0 gives min_value, 0.5 gives 0 and 1 gives max_value
		if (articulation <= 0.5f) {
			return min_value.value + (0.0f - min_value.value) * (articulation / 0.5f);
		}
		return max_value.value * ((articulation - 0.5f) / 0.5f);
	}
	return min_value.value + (max_value.value - min_value.value) * articulation;
}

void ArticulationModSource::set_min_value(float p_min) {
	min_value.set(p_min);
}

float ArticulationModSource::get_min_value() const {
	return min_value.shared;
}

void ArticulationModSource::set_max_value(float p_max) {
	max_value.set(p_max);
}

float ArticulationModSource::get_max_value() const {
	return max_value.shared;
}

void ArticulationModSource::set_bipolar(bool p_bipolar) {
	bipolar = p_bipolar;
}

bool ArticulationModSource::get_bipolar() const {
	return bipolar;
}

Ref<ModulationSource> ArticulationModSource::duplicate() const {
	Ref<ArticulationModSource> dup = memnew(ArticulationModSource);
	dup->set_min_value(min_value.shared);
	dup->set_max_value(max_value.shared);
	dup->set_bipolar(bipolar);
	return dup;
}

void ArticulationModSource::end_note_values() {
	min_value.end_note();
	max_value.end_note();
}

bool ArticulationModSource::find_field(const String &p_name, SynthSourceField &r_field) {
	r_field = SynthSourceField();
	r_field.lo = -FLT_MAX;
	r_field.hi = FLT_MAX;
	if (p_name == "min_value") {
		r_field.value = &min_value;
	} else if (p_name == "max_value") {
		r_field.value = &max_value;
	}
	return r_field.value != nullptr;
}

} //namespace godot