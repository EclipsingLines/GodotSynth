#include "synth_step_mod_source.h"
#include "../../core/synth_note_context.h"
#include <cmath>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {

void SynthStepModSource::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_steps", "steps"), &SynthStepModSource::set_steps);
	ClassDB::bind_method(D_METHOD("get_steps"), &SynthStepModSource::get_steps);
	ClassDB::bind_method(D_METHOD("set_rate", "steps_per_second"), &SynthStepModSource::set_rate);
	ClassDB::bind_method(D_METHOD("get_rate"), &SynthStepModSource::get_rate);
	ClassDB::bind_method(D_METHOD("set_glide", "share"), &SynthStepModSource::set_glide);
	ClassDB::bind_method(D_METHOD("get_glide"), &SynthStepModSource::get_glide);
	ClassDB::bind_method(D_METHOD("set_loop", "loop"), &SynthStepModSource::set_loop);
	ClassDB::bind_method(D_METHOD("get_loop"), &SynthStepModSource::get_loop);
	ADD_PROPERTY(PropertyInfo(Variant::PACKED_FLOAT32_ARRAY, "steps"), "set_steps", "get_steps");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "rate", PROPERTY_HINT_RANGE, "0.01,50,0.01,or_greater,suffix:steps/s"), "set_rate", "get_rate");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "glide", PROPERTY_HINT_RANGE, "0,1,0.01"), "set_glide", "get_glide");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "loop"), "set_loop", "get_loop");
}

bool SynthStepModSource::ends_silent() const {
	const int count = data->count.load(std::memory_order_relaxed);
	return !loop && (count == 0 || std::fabs(data->values[count - 1].load(std::memory_order_relaxed)) < 0.001f);
}

float SynthStepModSource::get_value(const Ref<SynthNoteContext> &context) const {
	if (context.is_null()) {
		return 0.0f;
	}
	const double position = place.at(context->get_note_time(), rate.value);
	const int count = data->count.load(std::memory_order_relaxed);
	if (count == 0) {
		over = true;
		return 0.0f;
	}
	const int64_t step = (int64_t)position;
	over = !loop && step >= count;
	if (over) {
		return data->values[count - 1].load(std::memory_order_relaxed);
	}
	const int index = (int)(step % count);
	const float value = data->values[index].load(std::memory_order_relaxed);
	const float slide_from = 1.0f - glide.value;
	const float within = (float)(position - (double)step);
	if (!(within > slide_from)) {
		return value;
	}
	const int next = loop ? (index + 1) % count : MIN(index + 1, count - 1);
	const float to = data->values[next].load(std::memory_order_relaxed);
	// Rounding can put t past 1 when glide is tiny.
	const float t = MIN((within - slide_from) / glide.value, 1.0f);
	return value * (1.0f - t) + to * t;
}

void SynthStepModSource::reset() {
	place.reset();
	over = false;
}

Ref<ModulationSource> SynthStepModSource::duplicate() const {
	Ref<SynthStepModSource> copy;
	copy.instantiate();
	copy->data = data; // So an edit of the steps reaches the voices that play
	copy->owns_data = false;
	copy->rate.set(rate.shared);
	copy->glide.set(glide.shared);
	copy->loop = loop;
	return copy;
}

void SynthStepModSource::set_steps(const PackedFloat32Array &p_steps) {
	if (p_steps.size() > MAX_STEPS) {
		UtilityFunctions::push_warning("SynthStepModSource: ", (int)p_steps.size(), " steps given, only the first ", MAX_STEPS, " are used.");
	}
	if (!owns_data) {
		data = std::make_shared<Steps>();
		owns_data = true;
	}
	const int count = MIN((int)p_steps.size(), MAX_STEPS);
	for (int i = 0; i < count; i++) {
		const float value = p_steps[i];
		data->values[i].store(std::isfinite(value) ? value : 0.0f, std::memory_order_relaxed);
	}
	data->count.store(count, std::memory_order_relaxed);
	emit_changed();
}

PackedFloat32Array SynthStepModSource::get_steps() const {
	PackedFloat32Array out;
	out.resize(data->count.load(std::memory_order_relaxed));
	for (int i = 0; i < out.size(); i++) {
		out[i] = data->values[i].load(std::memory_order_relaxed);
	}
	return out;
}

void SynthStepModSource::set_rate(float p_rate) {
	// Written so that NaN lands on the slowest rate.
	rate.set(p_rate > 0.01f ? MIN(p_rate, 1000.0f) : 0.01f);
	emit_changed();
}

void SynthStepModSource::set_glide(float p_glide) {
	glide.set(p_glide > 0.0f ? MIN(p_glide, 1.0f) : 0.0f);
	emit_changed();
}

void SynthStepModSource::set_loop(bool p_loop) {
	loop = p_loop;
	emit_changed();
}

void SynthStepModSource::end_note_values() {
	rate.end_note();
	glide.end_note();
}

bool SynthStepModSource::find_field(const String &p_name, SynthSourceField &r_field) {
	r_field = SynthSourceField();
	if (p_name == "rate") {
		r_field.value = &rate;
		r_field.lo = 0.01f;
		r_field.hi = 1000.0f;
	} else if (p_name == "glide") {
		r_field.value = &glide;
		r_field.hi = 1.0f;
	}
	return r_field.value != nullptr;
}

} // namespace godot
