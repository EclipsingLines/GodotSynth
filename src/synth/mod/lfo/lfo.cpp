#include "lfo.h"
#include "../../core/synth_note_context.h"
#include "../../core/wave_helper_cache.h"
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {

void LFO::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_rate", "rate"), &LFO::set_rate);
	ClassDB::bind_method(D_METHOD("get_rate"), &LFO::get_rate);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "rate", PROPERTY_HINT_RANGE, "0.01,20.0,0.01,suffix:Hz"), "set_rate", "get_rate");

	ClassDB::bind_method(D_METHOD("set_sync", "sync"), &LFO::set_sync);
	ClassDB::bind_method(D_METHOD("get_sync"), &LFO::get_sync);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "sync", PROPERTY_HINT_ENUM, "Off,Note,Song"), "set_sync", "get_sync");

	ClassDB::bind_method(D_METHOD("set_beats", "beats"), &LFO::set_beats);
	ClassDB::bind_method(D_METHOD("get_beats"), &LFO::get_beats);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "beats", PROPERTY_HINT_RANGE, "0.03125,64,0.00001,suffix:beats"), "set_beats", "get_beats");

	BIND_ENUM_CONSTANT(SYNC_OFF);
	BIND_ENUM_CONSTANT(SYNC_NOTE);
	BIND_ENUM_CONSTANT(SYNC_SONG);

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

	if (unlikely(sync != SYNC_OFF)) {
		const double position = sync == SYNC_SONG ? context->get_beat_position() : context->get_beats_since_note_on();
		const double turns = position / beats + phase_offset.value;
		// The position is below 0 before the music's beat 0.
		return amplitude.value * wave_value(static_cast<float>(turns - std::floor(turns)));
	}

	double time = context->get_note_time();
	if (unlikely(used_rate != rate.value)) {
		follow_rate(time);
	}
	double calculated_phase = fmod(time * rate.value + phase_offset.value + phase_shift, 1.0);
	return amplitude.value * wave_value(static_cast<float>(calculated_phase));
}

void LFO::follow_rate(double p_time) const {
	if (used_rate >= 0.0f) {
		phase_shift = fmod(phase_shift + p_time * ((double)used_rate - (double)rate.value), 1.0);
		if (phase_shift < 0.0) {
			phase_shift += 1.0;
		}
	}
	used_rate = rate.value;
}

float LFO::process(float time) {
	// Synced: as at 120 BPM.
	const double turns_per_second = sync == SYNC_OFF ? (double)rate.value : SynthTempo::DEFAULT_BPM / 60.0 / beats;
	phase = fmod(time * turns_per_second + phase_offset.value, 1.0);
	return amplitude.value * wave_value(static_cast<float>(phase));
}

void LFO::reset() {
	phase = 0.0;
	used_rate = -1.0f;
	phase_shift = 0.0;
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

void LFO::set_sync(Sync p_sync) {
	ERR_FAIL_INDEX_MSG((int)p_sync, 3, "LFO: unknown sync.");
	sync = p_sync;
	notify_property_list_changed();
}

void LFO::set_beats(float p_beats) {
	if (!Math::is_finite(p_beats) || !(p_beats > 0.0f)) {
		UtilityFunctions::push_warning("LFO: beats must be above 0, got " + String::num(p_beats));
		return;
	}
	// The inspector rounds 1/3 to 0.33333, which would leave the grid in minutes.
	const float parts = p_beats * 24.0f;
	if (Math::abs(parts - Math::round(parts)) < 0.0005f) {
		p_beats = Math::round(parts) / 24.0f;
	}
	beats = Math::clamp(p_beats, 1.0f / 32.0f, 64.0f);
}

void LFO::_validate_property(PropertyInfo &p_property) const {
	// Only the one that is used can be edited.
	if (p_property.name == StringName(sync == SYNC_OFF ? "beats" : "rate")) {
		p_property.usage |= PROPERTY_USAGE_READ_ONLY;
	}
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
