#include "synth_curve_mod_source.h"
#include "../../core/synth_note_context.h"
#include <cmath>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/callable_method_pointer.hpp>

namespace godot {

void SynthCurveModSource::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_curve", "curve"), &SynthCurveModSource::set_curve);
	ClassDB::bind_method(D_METHOD("get_curve"), &SynthCurveModSource::get_curve);
	ClassDB::bind_method(D_METHOD("set_duration", "seconds"), &SynthCurveModSource::set_duration);
	ClassDB::bind_method(D_METHOD("get_duration"), &SynthCurveModSource::get_duration);
	ClassDB::bind_method(D_METHOD("set_loop", "loop"), &SynthCurveModSource::set_loop);
	ClassDB::bind_method(D_METHOD("get_loop"), &SynthCurveModSource::get_loop);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "curve", PROPERTY_HINT_RESOURCE_TYPE, "Curve"), "set_curve", "get_curve");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "duration", PROPERTY_HINT_RANGE, "0.001,10,0.001,or_greater,exp,suffix:s"), "set_duration", "get_duration");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "loop"), "set_loop", "get_loop");
}

SynthCurveModSource::SynthCurveModSource() {
	table = std::make_shared<Table>();
	bake();
}

// Main thread.
void SynthCurveModSource::bake() {
	const float low = curve.is_valid() ? (float)curve->get_min_domain() : 0.0f;
	const float width = curve.is_valid() ? (float)curve->get_max_domain() - low : 0.0f;
	for (int i = 0; i <= SEGMENTS; i++) {
		// Without a curve: a line falling from 1 to 0, so that a new source is heard.
		float value = curve.is_valid() ? (float)curve->sample(low + width * ((float)i / SEGMENTS)) : 1.0f - (float)i / SEGMENTS;
		(*table)[i].store(std::isfinite(value) ? value : 0.0f, std::memory_order_relaxed);
	}
	emit_changed();
}

bool SynthCurveModSource::ends_silent() const {
	return !loop && std::fabs((*table)[SEGMENTS].load(std::memory_order_relaxed)) < 0.001f;
}

float SynthCurveModSource::get_value(const Ref<SynthNoteContext> &context) const {
	if (context.is_null()) {
		return 0.0f;
	}
	double position = place.at(context->get_note_time(), 1.0f / duration.value);
	over = !loop && position >= 1.0;
	if (loop) {
		position -= std::floor(position);
	} else if (over) {
		return (*table)[SEGMENTS].load(std::memory_order_relaxed);
	}
	const double x = position * SEGMENTS;
	const int i = MIN((int)x, SEGMENTS - 1);
	const float from = (*table)[i].load(std::memory_order_relaxed);
	const float to = (*table)[i + 1].load(std::memory_order_relaxed);
	const float t = (float)(x - i);
	return from * (1.0f - t) + to * t; // No overflow near the float limit
}

void SynthCurveModSource::reset() {
	place.reset();
	over = false;
}

Ref<ModulationSource> SynthCurveModSource::duplicate() const {
	Ref<SynthCurveModSource> copy;
	copy.instantiate();
	copy->curve = curve;
	copy->table = table; // So an edit of the curve reaches the voices that play
	copy->owns_table = false;
	copy->duration.set(duration.shared);
	copy->loop = loop;
	return copy;
}

void SynthCurveModSource::set_curve(const Ref<Curve> &p_curve) {
	const Callable rebake = callable_mp(this, &SynthCurveModSource::bake);
	if (owns_table && curve.is_valid() && curve->is_connected("changed", rebake)) {
		curve->disconnect("changed", rebake);
	}
	if (!owns_table) {
		table = std::make_shared<Table>();
		owns_table = true;
	}
	curve = p_curve;
	if (curve.is_valid()) {
		curve->connect("changed", rebake);
	}
	bake();
}

void SynthCurveModSource::set_duration(float p_duration) {
	// Written so that NaN lands on the shortest time.
	duration.set(p_duration > 0.001f ? MIN(p_duration, 3600.0f) : 0.001f);
	emit_changed();
}

void SynthCurveModSource::set_loop(bool p_loop) {
	loop = p_loop;
	emit_changed();
}

bool SynthCurveModSource::find_field(const String &p_name, SynthSourceField &r_field) {
	r_field = SynthSourceField();
	if (p_name == "duration") {
		r_field.value = &duration;
		r_field.lo = 0.001f;
		r_field.hi = 3600.0f;
	}
	return r_field.value != nullptr;
}

} // namespace godot
