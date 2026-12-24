#include "synth_level_mod_source.h"
#include "../../core/synth_level_tap.h"
#include "../../core/synth_note_context.h"
#include <cmath>
#include <godot_cpp/core/class_db.hpp>

namespace godot {

void SynthLevelModSource::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_follow", "follow"), &SynthLevelModSource::set_follow);
	ClassDB::bind_method(D_METHOD("get_follow"), &SynthLevelModSource::get_follow);
	ClassDB::bind_method(D_METHOD("set_attack_ms", "ms"), &SynthLevelModSource::set_attack_ms);
	ClassDB::bind_method(D_METHOD("get_attack_ms"), &SynthLevelModSource::get_attack_ms);
	ClassDB::bind_method(D_METHOD("set_release_ms", "ms"), &SynthLevelModSource::set_release_ms);
	ClassDB::bind_method(D_METHOD("get_release_ms"), &SynthLevelModSource::get_release_ms);
	ClassDB::bind_method(D_METHOD("set_sensitivity", "sensitivity"), &SynthLevelModSource::set_sensitivity);
	ClassDB::bind_method(D_METHOD("get_sensitivity"), &SynthLevelModSource::get_sensitivity);
	ClassDB::bind_method(D_METHOD("set_min_value", "value"), &SynthLevelModSource::set_min_value);
	ClassDB::bind_method(D_METHOD("get_min_value"), &SynthLevelModSource::get_min_value);
	ClassDB::bind_method(D_METHOD("set_max_value", "value"), &SynthLevelModSource::set_max_value);
	ClassDB::bind_method(D_METHOD("get_max_value"), &SynthLevelModSource::get_max_value);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "follow", PROPERTY_HINT_ENUM, "Level,Peak,Low,Mid,High"), "set_follow", "get_follow");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "attack_ms", PROPERTY_HINT_RANGE, "0,500,0.1,or_greater,suffix:ms"), "set_attack_ms", "get_attack_ms");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "release_ms", PROPERTY_HINT_RANGE, "0,2000,1,or_greater,suffix:ms"), "set_release_ms", "get_release_ms");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "sensitivity", PROPERTY_HINT_RANGE, "0,16,0.01,or_greater"), "set_sensitivity", "get_sensitivity");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "min_value", PROPERTY_HINT_RANGE, "0,1,0.01,or_less,or_greater"), "set_min_value", "get_min_value");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "max_value", PROPERTY_HINT_RANGE, "0,1,0.01,or_less,or_greater"), "set_max_value", "get_max_value");

	BIND_ENUM_CONSTANT(FOLLOW_LEVEL);
	BIND_ENUM_CONSTANT(FOLLOW_PEAK);
	BIND_ENUM_CONSTANT(FOLLOW_LOW);
	BIND_ENUM_CONSTANT(FOLLOW_MID);
	BIND_ENUM_CONSTANT(FOLLOW_HIGH);
}

void SynthLevelModSource::bind(const std::shared_ptr<SynthLevelTap> &p_tap) {
	static_assert((int)FOLLOW_HIGH == (int)SynthMeter::HIGH, "Follow names SynthMeter's values.");
	slot = p_tap ? p_tap->add((int)follow, attack_ms, release_ms) : -1;
	tap = slot >= 0 ? p_tap : nullptr;
}

void SynthLevelModSource::unbind() {
	tap = nullptr;
	slot = -1;
	emit_changed();
}

float SynthLevelModSource::get_value(const Ref<SynthNoteContext> &context) const {
	float level = 0.0f;
	// Unbound (a source on its own) or a context nothing plays: silence.
	if (tap && context.is_valid()) {
		const SynthNoteContext::FrameMap &map = context->level_map;
		if (map.frame >= 0) {
			const int64_t frame = map.frame + (int64_t)std::llround((context->get_absolute_time() - map.time) * map.rate);
			level = tap->read(slot, frame);
		}
	}
	float amount = level * sensitivity;
	amount = amount > 0.0f ? MIN(amount, 1.0f) : 0.0f; // NaN lands on 0
	return min_value + (max_value - min_value) * amount;
}

bool SynthLevelModSource::get_held_value(float &r_value) const {
	r_value = min_value;
	return true;
}

Ref<ModulationSource> SynthLevelModSource::duplicate() const {
	Ref<SynthLevelModSource> copy;
	copy.instantiate();
	copy->follow = follow;
	copy->attack_ms = attack_ms;
	copy->release_ms = release_ms;
	copy->sensitivity = sensitivity;
	copy->min_value = min_value;
	copy->max_value = max_value;
	return copy;
}

void SynthLevelModSource::set_follow(Follow p_follow) {
	ERR_FAIL_INDEX_MSG((int)p_follow, 5, "SynthLevelModSource: unknown follow.");
	follow = p_follow;
	unbind();
}

void SynthLevelModSource::set_attack_ms(float p_ms) {
	// Written so that NaN lands on 0.
	attack_ms = p_ms > 0.0f ? MIN(p_ms, 60000.0f) : 0.0f;
	unbind();
}

void SynthLevelModSource::set_release_ms(float p_ms) {
	release_ms = p_ms > 0.0f ? MIN(p_ms, 60000.0f) : 0.0f;
	unbind();
}

void SynthLevelModSource::set_sensitivity(float p_sensitivity) {
	sensitivity = p_sensitivity > 0.0f ? MIN(p_sensitivity, 1.0e6f) : 0.0f;
	emit_changed();
}

void SynthLevelModSource::set_min_value(float p_min) {
	ERR_FAIL_COND_MSG(!Math::is_finite(p_min), "SynthLevelModSource: min_value must be finite.");
	min_value = p_min;
	emit_changed();
}

void SynthLevelModSource::set_max_value(float p_max) {
	ERR_FAIL_COND_MSG(!Math::is_finite(p_max), "SynthLevelModSource: max_value must be finite.");
	max_value = p_max;
	emit_changed();
}

} // namespace godot
