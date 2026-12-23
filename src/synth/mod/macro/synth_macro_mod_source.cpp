#include "synth_macro_mod_source.h"
#include "../../core/synth_macros.h"
#include "../../core/synth_note_context.h"
#include <cmath>
#include <godot_cpp/core/class_db.hpp>

namespace godot {

void SynthMacroModSource::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_macro", "macro"), &SynthMacroModSource::set_macro);
	ClassDB::bind_method(D_METHOD("get_macro"), &SynthMacroModSource::get_macro);
	ClassDB::bind_method(D_METHOD("set_min_value", "value"), &SynthMacroModSource::set_min_value);
	ClassDB::bind_method(D_METHOD("get_min_value"), &SynthMacroModSource::get_min_value);
	ClassDB::bind_method(D_METHOD("set_max_value", "value"), &SynthMacroModSource::set_max_value);
	ClassDB::bind_method(D_METHOD("get_max_value"), &SynthMacroModSource::get_max_value);
	ClassDB::bind_method(D_METHOD("set_curve", "curve"), &SynthMacroModSource::set_curve);
	ClassDB::bind_method(D_METHOD("get_curve"), &SynthMacroModSource::get_curve);
	ADD_PROPERTY(PropertyInfo(Variant::STRING, "macro"), "set_macro", "get_macro");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "min_value", PROPERTY_HINT_RANGE, "0,1,0.01,or_less,or_greater"), "set_min_value", "get_min_value");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "max_value", PROPERTY_HINT_RANGE, "0,1,0.01,or_less,or_greater"), "set_max_value", "get_max_value");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "curve", PROPERTY_HINT_EXP_EASING, "positive_only"), "set_curve", "get_curve");
}

void SynthMacroModSource::bind(const std::shared_ptr<SynthMacroBlock> &p_block) {
	slot = p_block ? p_block->add(macro, 0.0f) : -1;
	block = slot >= 0 ? p_block : nullptr;
}

float SynthMacroModSource::shape(float p_value) const {
	const float shaped = curve == 1.0f ? p_value : std::pow(p_value, curve);
	return min_value + (max_value - min_value) * shaped;
}

float SynthMacroModSource::get_value(const Ref<SynthNoteContext> &context) const {
	// Unbound (a source on its own): the default of a macro nobody declared.
	return shape(block ? block->get_value(slot) : 0.0f);
}

bool SynthMacroModSource::get_held_value(float &r_value) const {
	if (!block) {
		return false;
	}
	r_value = shape(block->get_value(slot));
	return true;
}

Ref<ModulationSource> SynthMacroModSource::duplicate() const {
	Ref<SynthMacroModSource> copy;
	copy.instantiate();
	copy->macro = macro;
	copy->min_value = min_value;
	copy->max_value = max_value;
	copy->curve = curve;
	return copy;
}

void SynthMacroModSource::set_macro(const String &p_macro) {
	macro = p_macro;
	block = nullptr;
	slot = -1;
	emit_changed();
}

void SynthMacroModSource::set_min_value(float p_min) {
	min_value = p_min;
	emit_changed();
}

void SynthMacroModSource::set_max_value(float p_max) {
	max_value = p_max;
	emit_changed();
}

void SynthMacroModSource::set_curve(float p_curve) {
	// Written so that NaN lands on the smallest exponent.
	curve = p_curve > 0.01f ? MIN(p_curve, 100.0f) : 0.01f;
	emit_changed();
}

} // namespace godot
