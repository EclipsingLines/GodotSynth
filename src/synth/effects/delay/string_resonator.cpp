#include "string_resonator.h"
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>

namespace godot {

const char *SynthStringResonator::PARAM_DECAY = "decay";
const char *SynthStringResonator::PARAM_DAMPING = "damping";
const char *SynthStringResonator::PARAM_TRANSPOSE = "transpose";
const char *SynthStringResonator::PARAM_FINE = "fine";
const char *SynthStringResonator::PARAM_POSITION = "position";
const char *SynthStringResonator::PARAM_MIX = "mix";

void SynthStringResonator::_bind_methods() {
#define BIND_STRING_PARAMETER(m_name, m_hint)                                                                                   \
	ClassDB::bind_method(D_METHOD("set_" #m_name "_base_value", "value"), &SynthStringResonator::set_##m_name##_base_value);     \
	ClassDB::bind_method(D_METHOD("get_" #m_name "_base_value"), &SynthStringResonator::get_##m_name##_base_value);              \
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, #m_name, PROPERTY_HINT_RANGE, m_hint), "set_" #m_name "_base_value",               \
			"get_" #m_name "_base_value");                                                                                       \
	ClassDB::bind_method(D_METHOD("set_" #m_name "_parameter", "param"), &SynthStringResonator::set_##m_name##_parameter);       \
	ClassDB::bind_method(D_METHOD("get_" #m_name "_parameter"), &SynthStringResonator::get_##m_name##_parameter);                \
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, #m_name "_parameter", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),         \
			"set_" #m_name "_parameter", "get_" #m_name "_parameter");

	BIND_STRING_PARAMETER(decay, "0.05,20,0.01,exp,suffix:s")
	BIND_STRING_PARAMETER(damping, "0,1,0.01")
	BIND_STRING_PARAMETER(transpose, "-24,24,0.01,suffix:st")
	BIND_STRING_PARAMETER(fine, "-100,100,0.1,suffix:ct")
	BIND_STRING_PARAMETER(position, "0,0.5,0.001")
	BIND_STRING_PARAMETER(mix, "0,1,0.01")
#undef BIND_STRING_PARAMETER
}

SynthStringResonator::SynthStringResonator() {
	const auto add = [this](const char *p_name, float p_value, float p_min, float p_max) {
		Ref<ModulatedParameter> param = memnew(ModulatedParameter);
		param->set_base_value(p_value);
		param->set_mod_min(p_min);
		param->set_mod_max(p_max);
		set_parameter(p_name, param);
	};
	add(PARAM_DECAY, 2.0f, 0.05f, 20.0f);
	add(PARAM_DAMPING, 0.3f, 0.0f, 1.0f);
	add(PARAM_TRANSPOSE, 0.0f, -24.0f, 24.0f);
	add(PARAM_FINE, 0.0f, -100.0f, 100.0f);
	add(PARAM_POSITION, 0.0f, 0.0f, 0.5f);
	add(PARAM_MIX, 1.0f, 0.0f, 1.0f);
}

void SynthStringResonator::set_sample_rate(float p_sample_rate) {
	SynthAudioEffect::set_sample_rate(p_sample_rate);

	// Main thread only, before playback: allocating here is allowed.
	line.set_max_delay(DelayLine::samples_for(1.0f / MIN_FREQUENCY, sample_rate) + 8);
	fade.assign(static_cast<size_t>(FADE_SECONDS * sample_rate) + 1, 0.0f);
	smoothing = std::exp(-static_cast<float>(CONTROL_SAMPLES) / (SMOOTHING_SECONDS * sample_rate));
	reset();
}

void SynthStringResonator::clear_string() {
	line.clear();
	allpass_state = 0.0f;
	lowpass_state = 0.0f;
	blocker_in = 0.0f;
	blocker_state = 0.0f;
	level = 0.0f;
	whole = 0;
	control = 0;
	fresh = true;
	ringing = false;
}

void SynthStringResonator::reset() {
	clear_string();
	fade_at = 0;
	fade_end = 0;
	join_end = 0;
	last_input = 0.0f;
	input_slope = 0.0f;
	last_open = 1.0f;
}

// A new note is a new string. What the old one would still have played fades
// out over a few milliseconds, at its own pitch, beside the new one.
void SynthStringResonator::note_start() {
	SynthAudioEffect::note_start();
	fade_string();
}

// The seeded note has to start from a string as new as one that was never used,
// which note_start() has seen to; what still fades belongs to the note before.
void SynthStringResonator::reset_for_seed() {
	fade_string();
	join_end = 0;
}

void SynthStringResonator::fade_string() {
	if (!ringing) {
		fresh = true;
		control = 0;
		return;
	}
	const int length = static_cast<int>(fade.size());
	const int left = fade_end - fade_at; // Of an earlier fade, not yet heard
	// An input that has ended needs no leading over, and a pluck stays as it is.
	const bool held = std::fabs(last_input) > 1.0e-4f;
	join_open = last_open;
	join_at = 0;
	join_end = 0;
	delay.land();
	loop_gain.land();
	tap_delay.land();
	tap_amount.land();
	mix.land();
	allpass = allpass_exact;
	for (int i = 0; i < length; i++) {
		const float window = 0.5f + 0.5f * std::cos(static_cast<float>(Math::PI) * i / length);
		const float before = i < left ? fade[fade_at + i] : 0.0f;
		// Its input goes out under the same window: cut off at once, the step
		// would come back a period later. It goes on in its direction for a few
		// samples, so that there is no corner either. Only the string is kept,
		// the input of the new note is heard as it is.
		const float ahead = SLOPE_SAMPLES * (1.0f - std::exp(-(i + 1) / SLOPE_SAMPLES));
		const float input = held ? (last_input + input_slope * ahead) * window : 0.0f;
		const float string = tick(input) - input * last_open;
		fade[i] = before + string * mix.value * window;
	}
	fade_at = 0;
	fade_end = length;
	join_end = held ? length : 0;
	last_input = 0.0f;
	input_slope = 0.0f;
	clear_string();
}

void SynthStringResonator::tune(float p_pitch, float p_decay, float p_damping) {
	const double rate = sample_rate;
	const double frequency = CLAMP(440.0 * std::pow(2.0, (p_pitch - 69.0) / 12.0), (double)MIN_FREQUENCY, rate / 8.0);
	const double w = 2.0 * Math::PI * frequency / rate;
	const double cosine = std::cos(w);
	const double sine = std::sin(w);

	// Damping: a one pole low-pass from 500 Hz (damping 1) to none (0).
	double a = 0.0;
	if (p_damping > 0.001f) {
		a = std::exp(-2.0 * Math::PI * 500.0 / ((double)p_damping * p_damping * rate));
		// The largest pole that leaves 0.981 of the fundamental.
		const double kept = 0.981 * 0.981;
		const double q = kept * (1.0 - cosine) / (1.0 - kept);
		a = MIN(a, 1.0 + q - std::sqrt(q * (q + 2.0)));
	}
	const double lowpass_gain = (1.0 - a) / std::sqrt(1.0 - 2.0 * a * cosine + a * a);
	const double lowpass_delay = std::atan2(a * sine, 1.0 - a * cosine) / w;

	// DC blocker a hundredth of the fundamental up; it runs a little ahead.
	const double p = std::exp(-0.01 * w);
	const double blocker_gain = 0.5 * (1.0 + p) * std::sqrt((2.0 - 2.0 * cosine) / (1.0 - 2.0 * p * cosine + p * p));
	const double blocker_lead = (std::atan2(sine, 1.0 - cosine) - std::atan2(p * sine, 1.0 - p * cosine)) / w;

	const double total = rate / frequency - lowpass_delay + blocker_lead;
	const double period_gain = std::pow(10.0, -3.0 / ((double)MAX(p_decay, 0.01f) * frequency));
	// Above the fundamental the DC blocker passes everything, so what makes up
	// for it there must not take a harmonic over 1. The second passes the most.
	const double second = (1.0 - a) / std::sqrt(1.0 - 2.0 * a * std::cos(2.0 * w) + a * a);
	const double gain = MIN(MIN(period_gain / (lowpass_gain * blocker_gain), 1.02), 0.999999 / second);

	const int samples = static_cast<int>(total - ALLPASS_MIN);
	const double fraction = total - samples;
	allpass_exact = static_cast<float>(std::sin(0.5 * (1.0 - fraction) * w) / std::sin(0.5 * (1.0 + fraction) * w));
	allpass_offset = allpass_exact - static_cast<float>((1.0 - fraction) / (1.0 + fraction));

	lowpass = static_cast<float>(a);
	blocker = static_cast<float>(p);
	level_keep = static_cast<float>(std::exp(-0.1 * frequency / rate));
	delay.aim(static_cast<float>(total), fresh);
	loop_gain.aim(static_cast<float>(gain), fresh);
}

// Reads the parameters and the pitch, every CONTROL_SAMPLES samples from the
// note's start, so that block sizes do not matter.
void SynthStringResonator::update(const Ref<SynthNoteContext> &p_context) {
	const auto read = [&](const char *p_name, float p_fallback) {
		ModulatedParameter *param = find_parameter(p_name);
		const float value = param ? param->get_value(p_context) : p_fallback;
		return std::isfinite(value) ? value : p_fallback;
	};

	float wanted = p_context->get_sounding_note() + read(PARAM_TRANSPOSE, 0.0f) + read(PARAM_FINE, 0.0f) * 0.01f;
	wanted = std::isfinite(wanted) ? CLAMP(wanted, -24.0f, 150.0f) : 60.0f;
	const auto smooth = [&](float &r_value, float p_wanted) {
		if (fresh || std::fabs(p_wanted - r_value) < 0.0005f) {
			r_value = p_wanted;
		} else {
			r_value = p_wanted + (r_value - p_wanted) * smoothing;
		}
	};
	smooth(pitch, wanted);
	smooth(decay, read(PARAM_DECAY, 2.0f));
	smooth(damping, read(PARAM_DAMPING, 0.3f));
	if (fresh || pitch != applied_pitch || decay != applied_decay || damping != applied_damping) {
		applied_pitch = pitch;
		applied_decay = decay;
		applied_damping = damping;
		tune(pitch, decay, damping);
	} else {
		delay.aim(delay.target, false);
		loop_gain.aim(loop_gain.target, false);
	}

	// Smoothed as the pitch is: a jump of either would be heard.
	const float wanted_position = CLAMP(read(PARAM_POSITION, 0.0f), 0.0f, 0.5f);
	// While the tap is silent its place can jump.
	if (tapping < 0.001f) {
		position = wanted_position;
	}
	smooth(position, wanted_position);
	// The tap fades in over the first twentieth of the string.
	smooth(tapping, MIN(wanted_position * 20.0f, 1.0f));
	smooth(blend, CLAMP(read(PARAM_MIX, 1.0f), 0.0f, 1.0f));
	const float frequency = CLAMP(440.0f * std::pow(2.0f, (pitch - 69.0f) / 12.0f), MIN_FREQUENCY, sample_rate / 8.0f);
	tap_amount.aim(tapping, fresh);
	tap_delay.aim(MAX(position * sample_rate / frequency, 1.0f), fresh);
	mix.aim(blend, fresh);
	if (fresh) {
		allpass = allpass_exact;
		fresh = false;
	}
}

float SynthStringResonator::tick(float p_input, float p_offset, float p_weight) {
	const bool moving = delay.step != 0.0f;
	const int samples = static_cast<int>(delay.value - ALLPASS_MIN);
	if (moving) {
		const float fraction = delay.value - samples;
		allpass = (1.0f - fraction) / (1.0f + fraction) + allpass_offset;
	}
	if (samples != whole) {
		// Another read position: give the all-pass the output it would have had
		// there, or the step would be heard.
		if (whole != 0) {
			allpass_state = line.read_cubic(delay.value + 1.0f);
		}
		whole = samples;
	}
	allpass_state = allpass * (line.read(whole) - allpass_state) + line.read(whole + 1);
	lowpass_state = allpass_state + (lowpass_state - allpass_state) * lowpass;
	const float passed = lowpass_state * 0.5f * (1.0f + blocker);
	blocker_state = passed - blocker_in + blocker * blocker_state;
	blocker_in = passed;

	float open = CLAMP((2.0f * KNEE - level) * (1.0f / KNEE), 0.0f, 1.0f);
	open += (join_open - open) * p_weight;
	last_open = open;
	float value = (p_input - p_offset) * open + loop_gain.value * blocker_state;
	// No denormals in the loop.
	if (std::fabs(value) < 1.0e-15f) {
		value = 0.0f;
	}
	level = MAX(std::fabs(value), level * level_keep);
	if (level < 1.0e-15f) {
		level = 0.0f;
	}

	const float tapped = tap_amount.value > 0.0f ? value - tap_amount.value * line.read_linear(tap_delay.value) : value;
	line.push(value);
	return tapped + p_offset * open;
}

float SynthStringResonator::process_sample(float sample, const Ref<SynthNoteContext> &context) {
	if (!context.is_valid() || fade.empty()) {
		if (fade.empty()) {
			set_sample_rate(sample_rate); // Used without a chain, from a script
		}
		if (!context.is_valid()) {
			return sample;
		}
	}
	if (control == 0) {
		update(context);
	}
	float offset = 0.0f;
	float weight = 0.0f;
	if (join_at < join_end) {
		weight = 0.5f + 0.5f * std::cos(static_cast<float>(Math::PI) * join_at / join_end);
		offset = std::isfinite(sample) ? sample * weight : 0.0f;
		join_at++;
	}
	const float wet = tick(sample, offset, weight);
	input_slope = sample - last_input;
	last_input = sample;
	ringing = ringing || sample != 0.0f;
	const float blend = mix.value;
	float out = sample * (1.0f - blend) + wet * blend;
	if (fade_at < fade_end) {
		out += fade[fade_at++];
	}

	if (++control >= CONTROL_SAMPLES) {
		control = 0;
		delay.land();
		loop_gain.land();
		tap_delay.land();
		tap_amount.land();
		mix.land();
		allpass = allpass_exact;
	} else {
		delay.value += delay.step;
		loop_gain.value += loop_gain.step;
		tap_delay.value += tap_delay.step;
		tap_amount.value += tap_amount.step;
		mix.value += mix.step;
	}
	return out;
}

float SynthStringResonator::get_tail_length() const {
	// The decay is to -60 dB; a little more for a string above full scale.
	return get_tail_value(PARAM_DECAY, 2.0f) * 1.1f + 0.05f;
}

float SynthStringResonator::get_echo_gap() const {
	// The longest period.
	return 1.0f / MIN_FREQUENCY;
}

bool SynthStringResonator::can_mute_output() const {
	return is_modulated(PARAM_MIX);
}

Ref<SynthAudioEffect> SynthStringResonator::duplicate() const {
	Ref<SynthStringResonator> copy = memnew(SynthStringResonator);
	const Dictionary params = get_parameters();
	const Array names = params.keys();
	for (int i = 0; i < names.size(); i++) {
		const Ref<ModulatedParameter> param = params[names[i]];
		if (param.is_valid()) {
			copy->set_parameter(names[i], param->duplicate());
		}
	}
	copy->set_sample_rate(sample_rate);
	return copy;
}

#define STRING_PARAMETER(m_name, m_constant)                                                   \
	void SynthStringResonator::set_##m_name##_parameter(const Ref<ModulatedParameter> &param) { \
		if (param.is_valid()) {                                                                 \
			set_parameter(m_constant, param);                                                   \
		}                                                                                       \
	}                                                                                           \
	Ref<ModulatedParameter> SynthStringResonator::get_##m_name##_parameter() const {            \
		return get_parameter(m_constant);                                                       \
	}                                                                                           \
	void SynthStringResonator::set_##m_name##_base_value(float p_value) {                       \
		const Ref<ModulatedParameter> param = get_parameter(m_constant);                        \
		if (param.is_valid()) {                                                                 \
			param->set_base_value(p_value);                                                     \
		}                                                                                       \
	}                                                                                           \
	float SynthStringResonator::get_##m_name##_base_value() const {                             \
		const Ref<ModulatedParameter> param = get_parameter(m_constant);                        \
		return param.is_valid() ? param->get_base_value() : 0.0f;                               \
	}

STRING_PARAMETER(decay, PARAM_DECAY)
STRING_PARAMETER(damping, PARAM_DAMPING)
STRING_PARAMETER(transpose, PARAM_TRANSPOSE)
STRING_PARAMETER(fine, PARAM_FINE)
STRING_PARAMETER(position, PARAM_POSITION)
STRING_PARAMETER(mix, PARAM_MIX)

} // namespace godot
