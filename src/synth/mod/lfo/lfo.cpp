#include "lfo.h"
#include "../../core/synth_note_context.h"
#include "../../core/wave_helper_cache.h"

namespace godot {

void LFO::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_rate", "rate"), &LFO::set_rate);
	ClassDB::bind_method(D_METHOD("get_rate"), &LFO::get_rate);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "rate", PROPERTY_HINT_RANGE, "0.01,20.0,0.01,suffix:Hz"), "set_rate", "get_rate");

	ClassDB::bind_method(D_METHOD("set_wave_type", "wave_type"), &LFO::set_wave_type);
	ClassDB::bind_method(D_METHOD("get_wave_type"), &LFO::get_wave_type);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "wave_type", PROPERTY_HINT_ENUM, WAVE_ENUM_VALUES), "set_wave_type", "get_wave_type");

	ClassDB::bind_method(D_METHOD("set_amplitude", "amplitude"), &LFO::set_amplitude);
	ClassDB::bind_method(D_METHOD("get_amplitude"), &LFO::get_amplitude);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "amplitude", PROPERTY_HINT_RANGE, "0.0,1.0,0.01"), "set_amplitude", "get_amplitude");

	ClassDB::bind_method(D_METHOD("set_phase_offset", "phase_offset"), &LFO::set_phase_offset);
	ClassDB::bind_method(D_METHOD("get_phase_offset"), &LFO::get_phase_offset);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "phase_offset", PROPERTY_HINT_RANGE, "0.0,1.0,0.01"), "set_phase_offset", "get_phase_offset");

	ClassDB::bind_method(D_METHOD("set_pulse_width", "pulse_width"), &LFO::set_pulse_width);
	ClassDB::bind_method(D_METHOD("get_pulse_width"), &LFO::get_pulse_width);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "pulse_width", PROPERTY_HINT_RANGE, "0.01,0.99,0.01"), "set_pulse_width", "get_pulse_width");

	ClassDB::bind_method(D_METHOD("process", "time"), &LFO::process);
	ClassDB::bind_method(D_METHOD("reset"), &LFO::reset);
}

LFO::LFO() :
		rate(1.0f), wave_type(WaveHelper::SINE), amplitude(1.0f), phase_offset(0.0f), phase(0.0), pulse_width(0.5f) {
}

LFO::~LFO() {
}

float LFO::wave_value(float p_phase) const {
	const float value = WaveHelper::get_wave_sample(p_phase, wave_type, pulse_width.value);
	if (wave_type != WaveHelper::SUPER_SAW) {
		return value;
	}
	// The stacked saws are scaled by 1/sqrt(n), for level in the oscillators.
	// Divide by sqrt(n) again so the sum stays within -1 to 1.
	return value / std::sqrt(static_cast<float>(WaveHelper::get_super_saw_count(pulse_width.value)));
}

float LFO::get_value(const Ref<SynthNoteContext> &context) const {
	if (!context.is_valid()) {
		return 0.0f;
	}

	double time = context->get_note_time();
	if (unlikely(used_rate != rate.value)) {
		follow_rate(time);
	}
	double calculated_phase = fmod(time * rate.value + phase_offset.value, 1.0);
	if (unlikely(phase_shift != 0.0)) {
		calculated_phase = shifted_phase(time);
	}
	return amplitude.value * wave_value(static_cast<float>(calculated_phase));
}

void LFO::follow_rate(double p_time) const {
	if (used_rate >= 0.0f) {
		phase_shift += p_time * ((double)used_rate - (double)rate.value);
	}
	used_rate = rate.value;
}

double LFO::shifted_phase(double p_time) const {
	const double shifted = fmod(p_time * rate.value + phase_offset.value + phase_shift, 1.0);
	return shifted < 0.0 ? shifted + 1.0 : shifted;
}

float LFO::process(float time) {
	phase = fmod(time * rate.value + phase_offset.value, 1.0);
	return amplitude.value * wave_value(static_cast<float>(phase));
}

void LFO::reset() {
	phase = 0.0;
	used_rate = -1.0f;
	phase_shift = 0.0;
	end_note_values();
}

void LFO::end_note_values() {
	rate.end_note();
	amplitude.end_note();
	phase_offset.end_note();
	pulse_width.end_note();
}

bool LFO::find_field(const String &p_name, SynthSourceField &r_field) {
	r_field = SynthSourceField();
	r_field.hi = 1.0f;
	if (p_name == "rate") {
		r_field.value = &rate;
		r_field.lo = 0.01f;
		r_field.hi = 1000.0f;
	} else if (p_name == "amplitude") {
		r_field.value = &amplitude;
	} else if (p_name == "phase_offset") {
		r_field.value = &phase_offset;
	} else if (p_name == "pulse_width") {
		r_field.value = &pulse_width;
		r_field.lo = 0.01f;
		r_field.hi = 0.99f;
	}
	return r_field.value != nullptr;
}

void LFO::set_pulse_width(float p_pulse_width) {
	pulse_width.set(Math::clamp(p_pulse_width, 0.01f, 0.99f));
}

float LFO::get_pulse_width() const {
	return pulse_width.shared;
}

void LFO::set_rate(float p_rate) {
	rate.set(Math::max(0.01f, p_rate));
}

float LFO::get_rate() const {
	return rate.shared;
}

void LFO::set_wave_type(WaveHelper::WaveType p_wave_type) {
	wave_type = p_wave_type;
}

WaveHelper::WaveType LFO::get_wave_type() const {
	return wave_type;
}

void LFO::set_amplitude(float p_amplitude) {
	amplitude.set(Math::clamp(p_amplitude, 0.0f, 1.0f));
}

float LFO::get_amplitude() const {
	return amplitude.shared;
}

void LFO::set_phase_offset(float p_phase_offset) {
	phase_offset.set(Math::fmod(p_phase_offset, 1.0f));
}

float LFO::get_phase_offset() const {
	return phase_offset.shared;
}

} // namespace godot
