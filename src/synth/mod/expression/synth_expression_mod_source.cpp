#include "synth_expression_mod_source.h"
#include "../articulation/articulation_mod_source.h"
#include <cfloat>
#include <godot_cpp/core/class_db.hpp>

namespace godot {

void SynthExpressionModSource::_bind_methods() {
	ClassDB::bind_method(D_METHOD("get_value", "context"), &SynthExpressionModSource::get_value);

	ClassDB::bind_method(D_METHOD("set_slot", "slot"), &SynthExpressionModSource::set_slot);
	ClassDB::bind_method(D_METHOD("get_slot"), &SynthExpressionModSource::get_slot);
	ClassDB::bind_method(D_METHOD("set_min_value", "min"), &SynthExpressionModSource::set_min_value);
	ClassDB::bind_method(D_METHOD("get_min_value"), &SynthExpressionModSource::get_min_value);
	ClassDB::bind_method(D_METHOD("set_max_value", "max"), &SynthExpressionModSource::set_max_value);
	ClassDB::bind_method(D_METHOD("get_max_value"), &SynthExpressionModSource::get_max_value);
	ClassDB::bind_method(D_METHOD("set_bipolar", "bipolar"), &SynthExpressionModSource::set_bipolar);
	ClassDB::bind_method(D_METHOD("get_bipolar"), &SynthExpressionModSource::get_bipolar);

	ADD_PROPERTY(PropertyInfo(Variant::INT, "slot", PROPERTY_HINT_RANGE, "0,3,1"), "set_slot", "get_slot");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "min_value"), "set_min_value", "get_min_value");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "max_value"), "set_max_value", "get_max_value");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "bipolar"), "set_bipolar", "get_bipolar");
}

float SynthExpressionModSource::get_value(const Ref<SynthNoteContext> &context) const {
	ERR_FAIL_COND_V(context.is_null(), 0.0f);
	return synth_map_note_value(context->get_expression(slot), min_value.value, max_value.value, bipolar);
}

void SynthExpressionModSource::set_slot(int p_slot) {
	ERR_FAIL_INDEX_MSG(p_slot, SynthNoteContext::EXPRESSION_SLOTS, "SynthExpressionModSource: slots are 0 to 3.");
	slot = p_slot;
}

Ref<ModulationSource> SynthExpressionModSource::duplicate() const {
	Ref<SynthExpressionModSource> copy;
	copy.instantiate();
	copy->slot = slot;
	copy->set_min_value(min_value.shared);
	copy->set_max_value(max_value.shared);
	copy->bipolar = bipolar;
	return copy;
}

void SynthExpressionModSource::end_note_values() {
	min_value.end_note();
	max_value.end_note();
}

bool SynthExpressionModSource::find_field(const String &p_name, SynthSourceField &r_field) {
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

} // namespace godot
