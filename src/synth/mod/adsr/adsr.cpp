#include "adsr.h"
#include "../../core/synth_note_context.h"
#include <godot_cpp/variant/utility_functions.hpp>

using namespace godot;

constexpr float MIN_TIME = 0.00001f;
// The longest time a control can ask for.
constexpr float MAX_TIME = 60.0f;
// A sustain level that changes under a note moves at this rate.
constexpr float SUSTAIN_GLIDE_SECONDS = 0.005f;

void ADSR::_bind_methods() {
	// Bind processing and note control methods.
	ClassDB::bind_method(D_METHOD("reset"), &ADSR::reset);

	// Bind parameter setters/getters.
	ClassDB::bind_method(D_METHOD("set_attack", "value"), &ADSR::set_attack);
	ClassDB::bind_method(D_METHOD("get_attack"), &ADSR::get_attack);
	ClassDB::bind_method(D_METHOD("set_decay", "value"), &ADSR::set_decay);
	ClassDB::bind_method(D_METHOD("get_decay"), &ADSR::get_decay);
	ClassDB::bind_method(D_METHOD("set_sustain", "value"), &ADSR::set_sustain);
	ClassDB::bind_method(D_METHOD("get_sustain"), &ADSR::get_sustain);
	ClassDB::bind_method(D_METHOD("set_release", "value"), &ADSR::set_release);
	ClassDB::bind_method(D_METHOD("get_release"), &ADSR::get_release);

	// Bind curve type setters/getters
	ClassDB::bind_method(D_METHOD("set_attack_type", "type"), &ADSR::set_attack_type);
	ClassDB::bind_method(D_METHOD("get_attack_type"), &ADSR::get_attack_type);
	ClassDB::bind_method(D_METHOD("set_decay_type", "type"), &ADSR::set_decay_type);
	ClassDB::bind_method(D_METHOD("get_decay_type"), &ADSR::get_decay_type);
	ClassDB::bind_method(D_METHOD("set_release_type", "type"), &ADSR::set_release_type);
	ClassDB::bind_method(D_METHOD("get_release_type"), &ADSR::get_release_type);

	// Expose properties.
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "attack", PROPERTY_HINT_RANGE, "0.00001,5.0,0.00001,suffix:s"), "set_attack", "get_attack");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "decay", PROPERTY_HINT_RANGE, "0.00001,5.0,0.00001,suffix:s"), "set_decay", "get_decay");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "sustain_level", PROPERTY_HINT_RANGE, "0.0,1.0,0.01"), "set_sustain", "get_sustain");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "release", PROPERTY_HINT_RANGE, "0.00001,5.0,0.00001,suffix:s"), "set_release", "get_release");

	// Expose curve type properties with enum hints
	ADD_PROPERTY(PropertyInfo(Variant::INT, "attack_type", PROPERTY_HINT_ENUM, "Linear,Exponential,Logarithmic"), "set_attack_type", "get_attack_type");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "decay_type", PROPERTY_HINT_ENUM, "Linear,Exponential,Logarithmic"), "set_decay_type", "get_decay_type");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "release_type", PROPERTY_HINT_ENUM, "Linear,Exponential,Logarithmic"), "set_release_type", "get_release_type");

	// Expose enum constants.
	BIND_ENUM_CONSTANT(ATTACK);
	BIND_ENUM_CONSTANT(DECAY);
	BIND_ENUM_CONSTANT(SUSTAIN);
	BIND_ENUM_CONSTANT(RELEASE);
	BIND_ENUM_CONSTANT(OFF);

	// Expose curve type enum constants
	BIND_ENUM_CONSTANT(LINEAR);
	BIND_ENUM_CONSTANT(EXPONENTIAL);
	BIND_ENUM_CONSTANT(LOGARITHMIC);
}

ADSR::ADSR() {
	// Default ADSR values.
	attack = 0.1f;
	decay = 0.3f;
	sustain_level = 0.7f;
	release = 0.5f;
	release_level = 0.0f;
	release_start_level = 0.0f;
	// For display we assume a fixed sustain duration.
	default_sustain_time = 1.0f;

	// Default curve types
	attack_type = LINEAR;
	decay_type = LINEAR;
	release_type = LINEAR;

	// Initialize state
	current_level = 0.0f;
	current_stage = OFF;
	stage_start_time = 0.0;
}

ADSR::~ADSR() {
}

float ADSR::get_value(const Ref<SynthNoteContext> &context) const {
	if (!context.is_valid()) {
		return 0.0f;
	}

	const double abs_time = context->get_note_time();
	const bool is_note_on = context->get_is_note_on();

	if (unlikely(used_sustain != sustain_level.value)) {
		glide_sustain(abs_time);
	}

	// State machine transitions
	switch (current_stage) {
		case ADSR::OFF:
			if (is_note_on) {
				used_sustain = sustain_level.value;
				glide_time = -1.0;
				enter(ADSR::ATTACK, abs_time);
			}
			break;

		case ADSR::ATTACK:
			if (unlikely(stage_duration != attack.value)) {
				retime(attack.value, abs_time);
			}
			// A ringing note plays attack and decay out after its release.
			if (!is_note_on && !(ring.value > 0.0f)) {
				release_start_level = current_level; // Store the level at the start of release
				enter(ADSR::RELEASE, abs_time);
			} else if (abs_time - stage_start_time >= attack.value) {
				enter(ADSR::DECAY, abs_time);
			}
			break;

		case ADSR::DECAY:
			if (unlikely(stage_duration != decay.value)) {
				retime(decay.value, abs_time);
			}
			if (!is_note_on && !(ring.value > 0.0f)) {
				release_start_level = current_level; // Store the level at the start of release
				enter(ADSR::RELEASE, abs_time);
			} else if (abs_time - stage_start_time >= decay.value) {
				current_stage = ADSR::SUSTAIN;
			}
			break;

		case ADSR::SUSTAIN:
			if (!is_note_on) {
				release_start_level = current_level; // Store the level at the start of release
				enter(ADSR::RELEASE, abs_time);
			}
			break;

		case ADSR::RELEASE:
			if (unlikely(stage_duration != release.value)) {
				retime(release.value, abs_time);
			}
			if (is_note_on) {
				// Retrigger
				enter(ADSR::ATTACK, abs_time);
			} else if (abs_time - stage_start_time >= release.value) {
				current_stage = ADSR::OFF;
			}
			break;
	}

	// Calculate value based on current stage

	switch (current_stage) {
		case ADSR::ATTACK: {
			float t = CLAMP((abs_time - stage_start_time) / attack.value, 0.0f, 1.0f);

			// Apply the selected curve type for attack
			switch (attack_type) {
				case LINEAR:
					current_level = t;
					break;
				case EXPONENTIAL:
					current_level = t * t; // Simple exponential curve: t^2
					break;
				case LOGARITHMIC:
					current_level = Math::sqrt(t); // Simple logarithmic curve: sqrt(t)
					break;
			}
			break;
		}
		case ADSR::DECAY: {
			float t = CLAMP((abs_time - stage_start_time) / decay.value, 0.0f, 1.0f);

			// Apply the selected curve type for decay
			float decay_curve;
			switch (decay_type) {
				case LINEAR:
					decay_curve = t;
					break;
				case EXPONENTIAL:
					decay_curve = t * t; // Simple exponential curve: t^2
					break;
				case LOGARITHMIC:
					decay_curve = Math::sqrt(t); // Simple logarithmic curve: sqrt(t)
					break;
			}

			current_level = Math::lerp(1.0f, used_sustain, decay_curve);
			break;
		}
		case ADSR::SUSTAIN:
			current_level = used_sustain;
			break;
		case ADSR::RELEASE: {
			float t = CLAMP((abs_time - stage_start_time) / release.value, 0.0f, 1.0f);

			// Apply the selected curve type for release
			float release_curve;
			switch (release_type) {
				case LINEAR:
					release_curve = t;
					break;
				case EXPONENTIAL:
					release_curve = t * t; // Simple exponential curve: t^2
					break;
				case LOGARITHMIC:
					release_curve = Math::sqrt(t); // Simple logarithmic curve: sqrt(t)
					break;
			}

			// Use the stored release start level for consistent release behavior
			current_level = Math::lerp(release_start_level, 0.0f, release_curve);
			break;
		}
		case ADSR::OFF:
			current_level = 0.0f;
			break;
	}

	return current_level;
}

void ADSR::reset() {
	// Reset all state variables to initial values
	current_level = 0.0f;
	current_stage = OFF;
	stage_start_time = 0.0;
	glide_time = -1.0;
}

void ADSR::enter(Stage p_stage, double p_time) const {
	current_stage = p_stage;
	stage_start_time = p_time;
	stage_duration = p_stage == ATTACK ? attack.value : (p_stage == DECAY ? decay.value : release.value);
}

void ADSR::retime(float p_duration, double p_time) const {
	const double done = CLAMP((p_time - stage_start_time) / stage_duration, 0.0, 1.0);
	stage_start_time = p_time - done * p_duration;
	stage_duration = p_duration;
}

void ADSR::glide_sustain(double p_time) const {
	// The time is kept only while gliding, so a glide starts with a step of one
	// sample. It must move at once: a level that was changed and changed back
	// before it had moved would leave an old time behind.
	const double since = glide_time < 0.0 ? 1.0 / 48000.0 : std::max(p_time - glide_time, 0.0);
	const float step = (float)since / SUSTAIN_GLIDE_SECONDS;
	used_sustain = used_sustain < sustain_level.value ? std::min(used_sustain + step, sustain_level.value) : std::max(used_sustain - step, sustain_level.value);
	glide_time = used_sustain == sustain_level.value ? -1.0 : p_time;
}

void ADSR::end_note_values() {
	attack.end_note();
	decay.end_note();
	sustain_level.end_note();
	release.end_note();
	ring.end_note();
}

bool ADSR::find_field(const String &p_name, SynthSourceField &r_field) {
	r_field = SynthSourceField();
	r_field.lo = MIN_TIME;
	r_field.hi = MAX_TIME;
	if (p_name == "attack") {
		r_field.value = &attack;
	} else if (p_name == "decay") {
		r_field.value = &decay;
	} else if (p_name == "release") {
		r_field.value = &release;
	} else if (p_name == "sustain") {
		r_field.value = &sustain_level;
		r_field.lo = 0.0f;
		r_field.hi = 1.0f;
	} else if (p_name == "ring") {
		// The decay time, of a note that is not cut short by its release.
		r_field.value = &decay;
		r_field.mark = &ring;
	}
	return r_field.value != nullptr;
}

void ADSR::set_attack(float p_attack) {
	attack.set(std::max(p_attack, MIN_TIME));
}

float ADSR::get_attack() const {
	return attack.shared;
}

void ADSR::set_decay(float p_decay) {
	decay.set(std::max(p_decay, MIN_TIME));
}

float ADSR::get_decay() const {
	return decay.shared;
}

void ADSR::set_sustain(float p_sustain) {
	sustain_level.set(CLAMP(p_sustain, 0.0f, 1.0f));
}

float ADSR::get_sustain() const {
	return sustain_level.shared;
}

void ADSR::set_release(float p_release) {
	release.set(std::max(p_release, MIN_TIME));
}

float ADSR::get_release() const {
	return release.shared;
}

void ADSR::set_attack_type(CurveType p_type) {
	attack_type = p_type;
}

ADSR::CurveType ADSR::get_attack_type() const {
	return attack_type;
}

void ADSR::set_decay_type(CurveType p_type) {
	decay_type = p_type;
}

ADSR::CurveType ADSR::get_decay_type() const {
	return decay_type;
}

void ADSR::set_release_type(CurveType p_type) {
	release_type = p_type;
}

ADSR::CurveType ADSR::get_release_type() const {
	return release_type;
}
