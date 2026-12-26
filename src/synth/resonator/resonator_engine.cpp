#include "resonator_engine.h"
#include "../core/pitch_helper.h"
#include "../core/synth_note_context.h"
#include "../effects/effect_chain.h"
#include <algorithm>
#include <cmath>
#include <godot_cpp/core/class_db.hpp>

namespace godot {

namespace {

constexpr double LN_1000 = 6.907755278982137; // A decay of 60 dB.
constexpr double PI_2 = 6.283185307179586;
constexpr float SILENCE = 2.0e-5f; // About -94 dB: the note has rung out.
constexpr double MIN_FREQUENCY = 8.0;
constexpr float SMOOTHING_SECONDS = 0.002f;
// The string loop's DC shelf: 1 - DC_DEPTH * share at 0 Hz, 1 well above the
// corner, which is `share` of the note's frequency. At the widest share DC
// loses a fifth per period. A full DC blocker (gain 0) would lead so much near
// 0 Hz that the loop would gain a slow swing of a few Hz, which outlasts a
// short release; the depth grows with the share to stay clear of that. The
// shelf costs the fundamental about DC_DEPTH * share^3 per period. That must
// stay below what the decay asks and the damping filter does not already take,
// so long, damped high notes use a smaller share.
constexpr double DC_DEPTH = 4.0;
constexpr double DC_WIDEST_SHARE = 0.05;
// share^3 * decay * frequency / (1 - damping share) at most.
constexpr double DC_LONG_NOTE = 0.69;
// Highest note number; higher, negative and NaN notes are held to 0..127.
constexpr float MAX_NOTE = 127.0f;

// The damping parameter as the share of extra loss: partial k of a note decays
// in decay / (1 + share * (k^2 - 1)) seconds, so the fundamental keeps `decay`.
double damping_share(float p_damping) {
	return 0.98 * (double)p_damping * (double)p_damping;
}

} // namespace

void ResonatorEngine::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_mode", "mode"), &ResonatorEngine::set_mode);
	ClassDB::bind_method(D_METHOD("get_mode"), &ResonatorEngine::get_mode);
	ClassDB::bind_method(D_METHOD("set_mod_update_rate", "rate"), &ResonatorEngine::set_mod_update_rate);
	ClassDB::bind_method(D_METHOD("get_mod_update_rate"), &ResonatorEngine::get_mod_update_rate);
	ClassDB::bind_method(D_METHOD("set_parameter", "name", "param"), &ResonatorEngine::set_parameter);
	ClassDB::bind_method(D_METHOD("get_parameter", "name"), &ResonatorEngine::get_parameter);
	ClassDB::bind_method(D_METHOD("get_parameters"), &ResonatorEngine::get_parameters);
	ClassDB::bind_method(D_METHOD("get_ringing_modes"), &ResonatorEngine::get_ringing_modes);
	// Resource.duplicate() copies properties only; this is the engine's own copy.
	ClassDB::bind_method(D_METHOD("clone"), &ResonatorEngine::duplicate);

	BIND_ENUM_CONSTANT(MODE_STRING);
	BIND_ENUM_CONSTANT(MODE_MODAL);
}

ResonatorEngine::ResonatorEngine() {
}

ResonatorEngine::~ResonatorEngine() {
}

void ResonatorEngine::set_mode(Mode p_mode) {
	if (mode != p_mode) {
		mode = p_mode;
		clear_state();
		sounding = false;
	}
}

void ResonatorEngine::set_parameter(const String &p_name, const Ref<ModulatedParameter> &p_param) {
	parameters[p_name] = p_param;
	refresh_note_start_params(parameters);

	for (int i = 0; i < RESONATOR_PARAM_COUNT; i++) {
		if (p_name == RESONATOR_PARAMS[i].name) {
			params[i] = p_param.is_valid() ? p_param.ptr() : nullptr;
		}
	}
	if (p_name == RESONATOR_PARAMS[RESONATOR_AMPLITUDE].name) {
		amplitude_envelope = p_param.is_valid() ? Ref<ADSR>(Object::cast_to<ADSR>(p_param->get_mod_source().ptr())) : Ref<ADSR>();
	}
}

Ref<ModulatedParameter> ResonatorEngine::get_parameter(const String &p_name) const {
	if (parameters.has(p_name)) {
		return parameters[p_name];
	}
	return Ref<ModulatedParameter>();
}

Dictionary ResonatorEngine::get_parameters() const {
	return parameters;
}

float ResonatorEngine::read_parameter(ResonatorParam p_index, const Ref<SynthNoteContext> &p_context) const {
	const ResonatorParamInfo &info = RESONATOR_PARAMS[p_index];
	const float value = params[p_index] ? params[p_index]->get_value(p_context) : info.def;
	// Written so that NaN lands on the minimum.
	if (!(value > info.min)) {
		return info.min;
	}
	return value < info.max ? value : info.max;
}

void ResonatorEngine::clear_state() {
	std::fill(line, line + LINE_SIZE, 0.0f);
	std::fill(allpass_state, allpass_state + ALLPASS_SECTIONS, 0.0f);
	std::fill(mode_x, mode_x + RESONATOR_MODES, 0.0f);
	std::fill(mode_y, mode_y + RESONATOR_MODES, 0.0f);
	damping_state = 0.0f;
	dc_input = 0.0f;
	dc_output = 0.0f;
	write_index = 0;
	window_position = 0;
	peak = 0.0f;
}

void ResonatorEngine::note_start() {
	sounding = false;
	started = false;
	cleared = false;
	declick = last_output;
	// Every note starts from rest (and with the same noise), so there is nothing
	// extra to do for reset_phase_on_note.
	AudioStreamGeneratorEngine::note_start();
}

void ResonatorEngine::reset() {
	clear_state();
	sounding = false;
	started = false;
	cleared = false;
	forget_output();
	AudioStreamGeneratorEngine::reset();
}

void ResonatorEngine::reset_realtime() {
	clear_state();
	sounding = false;
	cleared = true; // render() ends the note: nothing is left to ring out.
	forget_output();
	AudioStreamGeneratorEngine::reset_realtime();
}

void ResonatorEngine::forget_output() {
	last_output = 0.0f;
	declick = 0.0f;
}

int ResonatorEngine::get_ringing_modes() const {
	int count = 0;
	for (int m = 0; m < RESONATOR_MODES; m++) {
		if (mode_x[m] != 0.0f || mode_y[m] != 0.0f) {
			count++;
		}
	}
	return count;
}

// The filters of the string loop, in loop order: damping, stiffness, DC.
float ResonatorEngine::filter_loop(float p_value, float p_pole, float p_k, float p_c, float p_dc, float p_depth) {
	damping_state = p_value + p_pole * (damping_state - p_value);
	float value = damping_state;
	for (int i = 0; i < ALLPASS_SECTIONS; i++) {
		const float passed = p_k * value + p_c * allpass_state[i];
		allpass_state[i] = p_c * value - p_k * allpass_state[i];
		value = passed;
	}
	const float blocked = value - dc_input + dc_output - p_dc * dc_output;
	dc_input = value;
	dc_output = blocked;
	return (1.0f - p_depth) * value + p_depth * (1.0f - 0.5f * p_dc) * blocked;
}

// Fills the delay line and the loop's filters as if the string had been
// swinging with the exciter's period all along: the pluck.
void ResonatorEngine::fill_string(const Ref<SynthNoteContext> &p_context) {
	const double period = (double)sample_rate / (double)frequency;
	const int length = CLAMP((int)std::lround(period), 2, LINE_SIZE - 1);
	const int burst = MIN(exciter.get_burst_length(), length);
	for (int i = 0; i < length; i++) {
		scratch[i] = i < burst ? exciter.next_raw() : 0.0f;
	}

	// Two one-poles around the period, twice, so that the result is periodic.
	const float alpha = exciter.get_coefficient();
	float lp1 = 0.0f;
	float lp2 = 0.0f;
	for (int pass = 0; pass < 2; pass++) {
		for (int i = 0; i < length; i++) {
			lp1 += alpha * (scratch[i] - lp1);
			lp2 += alpha * (lp1 - lp2);
			line[i] = lp2;
		}
	}

	// Pick position: the comb removes every partial with a node at that point.
	const float pick = read_parameter(RESONATOR_PICK_POSITION, p_context);
	const int offset = pick > 0.0f ? CLAMP((int)std::lround(pick * (float)length), 1, length - 1) : 0;
	double mean = 0.0;
	for (int i = 0; i < length; i++) {
		scratch[i] = offset > 0 ? line[i] - line[(i - offset + length) % length] : line[i];
		mean += scratch[i];
	}
	// No DC may stay in the loop, and the level follows the velocity only.
	mean /= (double)length;
	float largest = 0.0f;
	for (int i = 0; i < length; i++) {
		scratch[i] -= (float)mean;
		largest = MAX(largest, std::fabs(scratch[i]));
	}
	const float velocity = CLAMP(p_context->get_velocity(), 0.0f, 1.0f);
	const float scale = largest > 1.0e-9f ? velocity / largest : 0.0f;

	// The pluck is scratch[0..length) stretched to the exact period. spline()
	// reads it at a position within one length of that range (Catmull-Rom).
	const double stretch = (double)length / period;
	const auto spline = [&](double p_position) {
		const double u = p_position < 0.0 ? p_position + (double)length : (p_position >= (double)length ? p_position - (double)length : p_position);
		const int i = (int)u;
		const float f = (float)(u - (double)i);
		const float a = scratch[i > 0 ? i - 1 : length - 1];
		const float b = scratch[i < length ? i : 0];
		const float c = scratch[i + 1 < length ? i + 1 : i + 1 - length];
		const float d = scratch[i + 2 < length ? i + 2 : (i + 2 - length) % length];
		return scale * (b + 0.5f * f * (c - a + f * (2.0f * a - 5.0f * b + 4.0f * c - d + f * (3.0f * (b - c) + d - a))));
	};
	const auto wrap = [&](double p_position) {
		return p_position - (double)length * std::floor(p_position / (double)length);
	};

	// The first sample the line returns at time 0, if the note starts at
	// `p_start`: the delay line's own interpolation of the pluck.
	const double read_delay = delay.value;
	const double fraction = read_delay - (double)((int)read_delay - 1);
	const auto first_read = [&](double p_start) {
		const double f = fraction;
		// The pluck at f, f - 1, f - 2 and f - 3 samples, for a short period too.
		const auto at = [&](double p_time) {
			const double position = p_start + p_time * stretch;
			return (double)spline(std::fabs(p_time * stretch) < (double)length - 1.0 ? position : wrap(position));
		};
		return (float)(at(f) * (f - 1.0) * (f - 2.0) * (f - 3.0) / -6.0 + at(f - 1.0) * f * (f - 2.0) * (f - 3.0) * 0.5 +
				at(f - 2.0) * f * (f - 1.0) * (f - 3.0) * -0.5 + at(f - 3.0) * f * (f - 1.0) * (f - 2.0) / 6.0);
	};

	// The note starts where that sample is zero, at the quietest such place,
	// so there is no step.
	int crossing = -1;
	float quietest = 0.0f;
	float before = first_read((double)(length - 1));
	for (int i = 0; i < length; i++) {
		const float after = first_read((double)i);
		const float level = std::fabs(before) + std::fabs(after);
		if (before * after <= 0.0f && (crossing < 0 || level < quietest)) {
			crossing = i;
			quietest = level;
		}
		before = after;
	}
	double start = 0.0;
	if (crossing >= 0) {
		double low = (double)crossing - 1.0;
		double high = (double)crossing;
		const bool rising = first_read(low) < 0.0f;
		for (int pass = 0; pass < 16; pass++) {
			const double middle = 0.5 * (low + high);
			((first_read(middle) < 0.0f) == rising ? low : high) = middle;
		}
		start = 0.5 * (low + high);
	}

	// The read at time n lies `delay` behind the write and returns the pluck at
	// n. The delay grows by at most half a sample per sample, so a downward bend
	// never reads further back than this.
	double position = wrap(start + (read_delay - 1.0) * stretch);
	const int filled = MIN((int)read_delay + 4, (int)LINE_SIZE);
	for (int k = 1; k <= filled; k++) {
		line[LINE_SIZE - k] = spline(position);
		position -= stretch;
		position = position < 0.0 ? position + (double)length : position;
	}
	write_index = 0;

	// Run the filters over the periods before the note, to set their state.
	const int run_in = CLAMP(4 * (int)std::ceil(period), 512, 2 * LINE_SIZE);
	position = wrap(start - (double)(run_in + 1) * stretch);
	damping_state = spline(position);
	// The DC shelf is too slow to settle in the run-in. What it holds back in
	// the steady state follows from one period of its input.
	const double a = dc_coefficient.value;
	const double r = 1.0 - a;
	const int whole = (int)period;
	double weight = std::pow(r, (double)whole); // r^(-1 - n)
	double sum = 0.0;
	for (int n = -run_in; n < 0; n++) {
		position += stretch;
		position = position >= (double)length ? position - (double)length : position;
		filter_loop(spline(position), damping_pole.value, allpass_k.value, allpass_c.value, dc_coefficient.value, dc_depth.value);
		if (n >= -whole - 1) {
			sum += weight * dc_input * (n == -whole - 1 ? period - (double)whole : 1.0);
			weight /= r;
		}
	}
	const double held_next = a * sum / (1.0 - std::pow(r, period));
	const double held = (held_next - a * dc_input) / r;
	dc_output = (float)(dc_input - held);
}

void ResonatorEngine::excite(const Ref<SynthNoteContext> &p_context) {
	SynthNoteContext *ctx = p_context.ptr();
	declick = last_output;
	clear_state();
	sounding = true;
	started = true;
	cleared = false;
	releasing = ctx->is_note_off();
	samples = 0;
	time_origin = ctx->get_note_on_time();
	smoothing = 1.0f - std::exp(-(float)mod_update_rate / (SMOOTHING_SECONDS * sample_rate));
	declick_coefficient = std::exp(-1.0f / (SMOOTHING_SECONDS * sample_rate));

	if (!(ctx->get_velocity() > 0.0f)) {
		finish_note(ctx);
	}
}

void ResonatorEngine::update_string(const Ref<SynthNoteContext> &p_context, bool p_snap) {
	const float decay_time = read_parameter(RESONATOR_DECAY, p_context);
	const float damping = read_parameter(RESONATOR_DAMPING, p_context);
	const float stiffness = read_parameter(RESONATOR_STIFFNESS, p_context);
	const float release_time = releasing ? read_parameter(RESONATOR_RELEASE, p_context) : 0.0f;

	// Nothing to recompute for a note that is not being modulated.
	const float key[5] = { frequency, decay_time, damping, stiffness, release_time };
	if (!p_snap && std::equal(key, key + 5, string_key)) {
		aim_string();
		return;
	}
	std::copy(key, key + 5, string_key);
	const double share = damping_share(damping);

	const double period = (double)sample_rate / (double)frequency;
	const double w = PI_2 / period;
	const double cos_w = std::cos(w);
	const double sin_w = std::sin(w);
	const double half = std::sin(0.5 * w);
	const double s = half * half;

	// Stiffness: all-pass sections that delay low partials more than high ones.
	// Their delay at DC is kept to a fraction of the period.
	const double longest = CLAMP(period / 16.0, 1.0, 12.0);
	const double slowest = 1.0 + (double)stiffness * (longest - 1.0);
	const double k = (1.0 - slowest) / (1.0 + slowest);
	const double allpass_delay = ALLPASS_SECTIONS * (1.0 - 2.0 * std::atan2(k * sin_w, 1.0 + k * cos_w) / w);
	const double allpass_group = ALLPASS_SECTIONS * (1.0 - k * k) / (1.0 + 2.0 * k * cos_w + k * k);

	// The damping one-pole takes `share` of the loss per round trip at the
	// fundamental; the loss depends on the round trip's group delay, which
	// depends on the pole, hence two passes.
	double pole = 0.0;
	double pole_delay = 0.0;
	double pole_group = 0.0;
	double gain = 0.0;
	// The DC shelf: a one-pole high-pass (pole 1 - a) next to a share that passes.
	// It leads a little at the fundamental, so the line is made that much longer.
	const double corner_share = std::min(DC_WIDEST_SHARE, std::cbrt(DC_LONG_NOTE * (1.0 - share) / ((double)decay_time * (double)frequency)));
	const double depth = DC_DEPTH * corner_share;
	const double a = 1.0 - std::exp(-PI_2 * corner_share * (double)frequency / (double)sample_rate);
	// Its response at the fundamental is re + j im.
	const double mixed = depth * (1.0 - 0.5 * a);
	const double denominator = a * a + 4.0 * (1.0 - a) * s;
	const double re = (1.0 - depth) + mixed * 2.0 * s * (2.0 - a) / denominator;
	const double im = mixed * a * sin_w / denominator;
	const double dc_delay = -std::atan2(im, re) / w;
	// The group delay is minus the derivative of the phase atan2(im, re).
	const double re_slope = mixed * (2.0 - a) * sin_w * a * a / (denominator * denominator);
	const double im_slope = mixed * a * (cos_w * denominator - 2.0 * (1.0 - a) * sin_w * sin_w) / (denominator * denominator);
	const double dc_group = -(im_slope * re - re_slope * im) / (re * re + im * im);
	const double dc_magnitude = std::sqrt(re * re + im * im);

	double round_trip = period;
	for (int pass = 0; pass < 3; pass++) {
		round_trip = period - pole_delay + pole_group - dc_delay + dc_group;
		gain = std::exp(-LN_1000 * round_trip / ((double)sample_rate * (double)decay_time));
		const double kept = std::max(std::pow(gain, share), 1.0e-3);
		const double q = (1.0 / (kept * kept) - 1.0) / (4.0 * s);
		pole = 2.0 * q / (2.0 * q + 1.0 + std::sqrt(4.0 * q + 1.0));
		pole_delay = std::atan2(pole * sin_w, 1.0 - pole * cos_w) / w;
		pole_group = (pole * cos_w - pole * pole) / (1.0 - 2.0 * pole * cos_w + pole * pole);
	}
	const double pole_magnitude = (1.0 - pole) / std::sqrt(1.0 - 2.0 * pole * cos_w + pole * pole);
	// The note decays, and the pole delays a decaying sine more than a steady
	// one: tune for the decaying one, or short damped low notes go flat.
	const double decaying = std::min(pole * std::exp(LN_1000 / ((double)sample_rate * (double)decay_time)), 0.9999);
	const double tuning_delay = std::atan2(decaying * sin_w, 1.0 - decaying * cos_w) / w;

	// Fractional delay: third-order Lagrange. Correct for its own phase delay at
	// the fundamental and measure its magnitude there.
	const double wanted = period - tuning_delay - allpass_delay - dc_delay;
	double length = wanted;
	double magnitude = 1.0;
	for (int pass = 0; pass < 2; pass++) {
		length = CLAMP(length, 2.0, (double)(LINE_SIZE - 4));
		const int base = (int)length - 1;
		const double f = length - base;
		const double h0 = -(f - 1.0) * (f - 2.0) * (f - 3.0) / 6.0;
		const double h1 = f * (f - 2.0) * (f - 3.0) / 2.0;
		const double h2 = -f * (f - 1.0) * (f - 3.0) / 2.0;
		const double h3 = f * (f - 1.0) * (f - 2.0) / 6.0;
		const double cos_2w = 2.0 * cos_w * cos_w - 1.0;
		const double sin_2w = 2.0 * sin_w * cos_w;
		const double cos_3w = cos_w * (2.0 * cos_2w - 1.0);
		const double sin_3w = sin_w * (2.0 * cos_2w + 1.0);
		const double real = h0 + h1 * cos_w + h2 * cos_2w + h3 * cos_3w;
		const double imaginary = -(h1 * sin_w + h2 * sin_2w + h3 * sin_3w);
		magnitude = std::sqrt(real * real + imaginary * imaginary);
		if (pass == 0) {
			const double actual = base - std::atan2(imaginary, real) / w;
			length += wanted - actual;
		}
	}

	// Make up the filters' loss at the fundamental. Every filter has a gain of at
	// most 1 at all frequencies, so a loop gain below 1 is always stable.
	double total = gain / (pole_magnitude * magnitude * dc_magnitude);
	if (releasing) {
		const double extra = std::max(0.0, 1.0 / release_time - 1.0 / (double)decay_time);
		total = std::min(total, 0.999999) * std::exp(-LN_1000 * round_trip * extra / (double)sample_rate);
	}
	total = std::min(total, 0.999999);

	window_length = (int)period + 8;
	string_target[0] = (float)length;
	string_target[1] = (float)total;
	string_target[2] = (float)pole;
	string_target[3] = (float)k;
	string_target[4] = (float)std::sqrt(1.0 - k * k);
	string_target[5] = (float)a;
	string_target[6] = (float)depth;
	if (p_snap) {
		delay.snap(string_target[0]);
		loop_gain.snap(string_target[1]);
		damping_pole.snap(string_target[2]);
		allpass_k.snap(string_target[3]);
		allpass_c.snap(string_target[4]);
		dc_coefficient.snap(string_target[5]);
		dc_depth.snap(string_target[6]);
	} else {
		aim_string();
	}
}

// One control period's step towards the targets.
void ResonatorEngine::aim_string() {
	const float inv = 1.0f / (float)mod_update_rate;
	delay.aim(string_target[0], smoothing, inv);
	// The read position moves at most half a sample per sample: a jump of
	// octaves becomes a short glide instead of a scan through the line.
	delay.limit_step(0.5f, (float)mod_update_rate);
	loop_gain.aim(string_target[1], smoothing, inv);
	damping_pole.aim(string_target[2], smoothing, inv);
	allpass_k.aim(string_target[3], smoothing, inv);
	allpass_c.aim(string_target[4], smoothing, inv);
	dc_coefficient.aim(string_target[5], smoothing, inv);
	dc_depth.aim(string_target[6], smoothing, inv);
}

void ResonatorEngine::update_modes(const Ref<SynthNoteContext> &p_context, bool p_snap) {
	const float key[6] = {
		frequency,
		read_parameter(RESONATOR_DECAY, p_context),
		read_parameter(RESONATOR_DAMPING, p_context),
		read_parameter(RESONATOR_MATERIAL, p_context),
		read_parameter(RESONATOR_STRIKE_POSITION, p_context),
		releasing ? read_parameter(RESONATOR_RELEASE, p_context) : 0.0f,
	};
	// Nothing to recompute for a note that is not being modulated.
	if (p_snap || !std::equal(key, key + 6, mode_key)) {
		std::copy(key, key + 6, mode_key);
		compute_modes(key);
	}

	const float inv = 1.0f / (float)mod_update_rate;
	for (int m = 0; m < RESONATOR_MODES; m++) {
		if (p_snap) {
			mode_weight[m] = mode_weight_goal[m] = mode_weight_target[m];
			mode_weight_step[m] = 0.0f;
		} else {
			mode_weight[m] = mode_weight_goal[m];
			mode_weight_goal[m] += smoothing * (mode_weight_target[m] - mode_weight_goal[m]);
			mode_weight_step[m] = (mode_weight_goal[m] - mode_weight[m]) * inv;
		}
	}
}

void ResonatorEngine::compute_modes(const float *p_key) {
	const double hertz = p_key[0];
	const float decay_time = p_key[1];
	const double share = damping_share(p_key[2]);
	const float material = p_key[3];
	const float strike = p_key[4];
	const float release_time = p_key[5];

	const int row = MIN((int)material, RESONATOR_MATERIALS - 2);
	const float blend = material - (float)row;
	const ResonatorMaterial &a = RESONATOR_MATERIAL_TABLE[row];
	const ResonatorMaterial &b = RESONATOR_MATERIAL_TABLE[row + 1];

	// Strike position along the object, from near an edge to the middle.
	const float position = 0.07f + 0.43f * strike;
	float weights[RESONATOR_MODES];
	float sum = 0.0f;
	float squares = 0.0f;
	for (int m = 0; m < RESONATOR_MODES; m++) {
		const float gain = a.gain[m] + blend * (b.gain[m] - a.gain[m]);
		weights[m] = gain * std::sin((float)Math::PI * (float)(m + 1) * position);
		sum += std::fabs(weights[m]);
		squares += weights[m] * weights[m];
	}
	// Between the worst case (all modes peak together) and the RMS sum: the
	// modes are inharmonic and rarely line up.
	const float norm = MAX(0.5f * (sum + std::sqrt(squares)), 1.0e-6f);

	for (int m = 0; m < RESONATOR_MODES; m++) {
		const float ratio = a.ratio[m] + blend * (b.ratio[m] - a.ratio[m]);
		const double relative = hertz * ratio / (double)sample_rate;
		// Fade out between 0.40 and 0.47 of the sample rate.
		const float audible = (float)CLAMP((0.47 - relative) / 0.07, 0.0, 1.0);

		const float partial = MAX(ratio, 1.0f);
		double t60 = decay_time * (a.decay[m] + blend * (b.decay[m] - a.decay[m])) / (1.0 + share * (partial * partial - 1.0));
		if (release_time > 0.0f) {
			t60 = std::min(t60, (double)release_time);
		}
		const double radius = std::exp(-LN_1000 / (t60 * (double)sample_rate));
		const double angle = PI_2 * std::min(relative, 0.47);
		mode_cos[m] = (float)(radius * std::cos(angle));
		mode_sin[m] = (float)(radius * std::sin(angle));
		mode_input[m] = audible > 0.0f ? 1.0f : 0.0f;
		mode_weight_target[m] = audible * weights[m] / norm;
	}
}

float ResonatorEngine::next_string_sample() {
	const float length = delay.next();
	const int base = (int)length - 1;
	const float f = length - (float)base;
	const float f1 = f - 1.0f;
	const float f2 = f - 2.0f;
	const float f3 = f - 3.0f;
	const int read = write_index - base;
	const float out = line[read & LINE_MASK] * (f1 * f2 * f3 * (-1.0f / 6.0f)) +
			line[(read - 1) & LINE_MASK] * (f * f2 * f3 * 0.5f) +
			line[(read - 2) & LINE_MASK] * (f * f1 * f3 * -0.5f) +
			line[(read - 3) & LINE_MASK] * (f * f1 * f2 * (1.0f / 6.0f));

	const float pole = damping_pole.next();
	const float k = allpass_k.next();
	const float c = allpass_c.next();
	float value = filter_loop(out, pole, k, c, dc_coefficient.next(), dc_depth.next());

	value *= loop_gain.next();
	// A guard for extreme modulation; a normal note stays within 1. Tiny values
	// are flushed to keep the CPU off denormals.
	value = CLAMP(value, -2.0f, 2.0f);
	if (std::fabs(value) < 1.0e-15f) {
		value = 0.0f;
		damping_state = 0.0f;
		dc_input = 0.0f;
		dc_output = 0.0f;
	}
	line[write_index] = value;
	write_index = (write_index + 1) & LINE_MASK;

	// The note has rung out when a whole period written to the line is silent.
	peak = MAX(peak, std::fabs(value));
	if (++window_position >= window_length) {
		if (peak < SILENCE) {
			sounding = false;
		}
		peak = 0.0f;
		window_position = 0;
	}
	return out;
}

float ResonatorEngine::next_modal_sample() {
	const float input = exciter.is_done() ? 0.0f : exciter.next();
	float out = 0.0f;
	for (int m = 0; m < RESONATOR_MODES; m++) {
		const float x = mode_cos[m] * mode_x[m] - mode_sin[m] * mode_y[m] + input * mode_input[m];
		const float y = mode_sin[m] * mode_x[m] + mode_cos[m] * mode_y[m];
		mode_x[m] = x;
		mode_y[m] = y;
		out += y * mode_weight[m];
		mode_weight[m] += mode_weight_step[m];
	}
	return out;
}

// Called once per control period: the bank has rung out when its states are
// silent. A mode that has died is flushed, long before it reaches denormals
// (the upper modes die while the lower ones ring on).
bool ResonatorEngine::flush_modes() {
	float energy = 0.0f;
	for (int m = 0; m < RESONATOR_MODES; m++) {
		const float level = std::fabs(mode_x[m]) + std::fabs(mode_y[m]);
		if (level < 1.0e-15f) {
			mode_x[m] = 0.0f;
			mode_y[m] = 0.0f;
		}
		energy += level;
	}
	return energy < SILENCE && exciter.is_done();
}

// The string or object is silent: end the note through the context's states.
void ResonatorEngine::finish_note(SynthNoteContext *p_context) {
	sounding = false;
	// Denormals: nothing below the silence threshold is kept.
	std::fill(mode_x, mode_x + RESONATOR_MODES, 0.0f);
	std::fill(mode_y, mode_y + RESONATOR_MODES, 0.0f);
	if (p_context->get_is_note_on()) {
		p_context->end_note(); // Not a release: mono's held notes end with it.
	}
	// The voice sets this once per block; a note ending inside a block must not
	// skip its effect tail.
	p_context->set_has_active_tail(has_effects());
	p_context->update_amplitude(0.0f);
}

PackedFloat32Array ResonatorEngine::process_block(int buffer_size, const Ref<SynthNoteContext> &context, const bool &use_fast_pitch) {
	PackedFloat32Array output_buffer;
	if (buffer_size <= 0) {
		return output_buffer;
	}
	output_buffer.resize(buffer_size);
	render(output_buffer.ptrw(), buffer_size, context, use_fast_pitch);
	return output_buffer;
}

void ResonatorEngine::render(float *out, int frames, const Ref<SynthNoteContext> &context, bool use_fast_pitch) {
	if (!context.is_valid()) {
		std::fill(out, out + frames, 0.0f);
		return;
	}
	SynthNoteContext *ctx = context.ptr();
	// Every note is played, so that it rings out and frees its voice.
	const float raw_note = ctx->get_note();
	const float note = raw_note > 0.0f ? MIN(raw_note, MAX_NOTE) : 0.0f; // NaN: 0.
	if (!ctx->is_note_ready() && (ctx->get_is_note_triggered() || (!started && !ctx->is_note_finished()))) {
		excite(context);
		// Nothing of the string is left to chance, but the note's variation and
		// random modulation sources are: a "seed" control repeats them.
		const float seed = seed_parameter != nullptr ? seed_parameter->get_base_value() : 0.0f;
		ctx->note_seed = seed >= 1.0f ? (uint32_t)MIN(seed, 16777215.0f) + 0x9e3779b9u : 0u;
		ctx->set_is_note_triggered(false);
	}
	if (cleared && started) {
		cleared = false;
		finish_note(ctx);
	}

	EffectChain *chain = effect_chain.is_valid() ? effect_chain.ptr() : nullptr;
	const double seconds_per_sample = 1.0 / (double)sample_rate;

	for (int i = 0; i < frames; i++) {
		float sample = 0.0f;
		if (started) {
			ctx->update_time(time_origin + (double)samples * seconds_per_sample);
		}

		// Ended from outside (an envelope's release): stop on this very sample,
		// whatever the block size.
		if (sounding && ctx->is_note_finished()) {
			sounding = false;
		}

		if (sounding) {
			if (samples % mod_update_rate == 0) {
				const bool first = samples == 0;
				releasing = ctx->is_note_off();

				const float semitones = note - 69.0f + pitch_offset + read_parameter(RESONATOR_PITCH, context);
				ctx->set_sounding_note(semitones + 69.0f);
				const float hertz = use_fast_pitch ? 440.0f * PitchHelper::fast_pitch_extended(semitones)
												   : 440.0f * std::pow(2.0f, semitones / 12.0f);
				// Range: see docs/engines.md.
				const double highest = mode == MODE_STRING ? sample_rate / 10.0 : sample_rate * 0.45;
				const double lowest = mode == MODE_STRING ? MAX(MIN_FREQUENCY, (double)sample_rate / (LINE_SIZE - 64)) : MIN_FREQUENCY;
				// Written so that a NaN note lands on the lowest frequency.
				frequency = (float)(hertz > lowest ? MIN((double)hertz, highest) : lowest);

				if (first) {
					exciter.start(note, sample_rate, frequency, CLAMP(ctx->get_velocity(), 0.0f, 1.0f),
							read_parameter(RESONATOR_BRIGHTNESS, context), read_parameter(RESONATOR_NOISE, context),
							mode == MODE_MODAL);
				}
				if (mode == MODE_STRING) {
					update_string(context, first);
					if (first) {
						fill_string(context);
					}
				} else if (!first && flush_modes()) {
					finish_note(ctx);
				} else {
					update_modes(context, first);
				}

				const float level = read_parameter(RESONATOR_AMPLITUDE, context);
				// An envelope is already smooth and must reach silence on time;
				// anything else is smoothed against clicks.
				const bool enveloped = amplitude_envelope.is_valid() &&
						params[RESONATOR_AMPLITUDE]->get_mod_source().ptr() == amplitude_envelope.ptr();
				if (enveloped && releasing && amplitude_envelope->is_release_finished()) {
					ctx->update_amplitude(level);
				}
				if (first || enveloped) {
					amplitude.snap(level);
				} else {
					amplitude.aim(level, smoothing, 1.0f / (float)mod_update_rate);
				}

				// An envelope that has decayed to nothing leaves nothing to hear.
				// One whose times changed under it is asked where it is.
				if (enveloped && params[RESONATOR_AMPLITUDE]->get_mod_type() == MODULATION_ABSOLUTE &&
						!params[RESONATOR_AMPLITUDE]->get_invert_mod() && params[RESONATOR_AMPLITUDE]->get_mod_min() <= 0.0f &&
						(amplitude_envelope->is_changed()
										? amplitude_envelope->is_resting_at_zero()
										: amplitude_envelope->get_sustain() <= 0.0f &&
												ctx->get_note_time() > amplitude_envelope->get_attack() + amplitude_envelope->get_decay() + 0.02f)) {
					finish_note(ctx);
				}
			}

			if (sounding) {
				sample = (mode == MODE_STRING ? next_string_sample() : next_modal_sample()) * amplitude.next();
				if (!sounding) {
					finish_note(ctx);
				}
			}
		}
		if (started) {
			samples++;
		}

		if (declick != 0.0f) {
			sample += declick;
			declick *= declick_coefficient;
			if (std::fabs(declick) < 1.0e-6f) {
				declick = 0.0f;
			}
		}
		last_output = sample;

		if (chain) {
			sample = chain->process_sample(sample, context);
		}
		out[i] = sample;
	}
}

Ref<AudioStreamGeneratorEngine> ResonatorEngine::duplicate() const {
	Ref<ResonatorEngine> copy = memnew(ResonatorEngine);
	copy->set_mode(mode);
	copy->set_mod_update_rate(mod_update_rate);
	copy->set_reset_phase_on_note(reset_phase_on_note);
	copy->copy_note_variation(*this);
	copy->set_sample_rate(get_sample_rate());

	const Array names = parameters.keys();
	for (int i = 0; i < names.size(); i++) {
		const String name = names[i];
		const Ref<ModulatedParameter> param = parameters[name];
		if (param.is_valid()) {
			copy->set_parameter(name, param->duplicate());
		}
	}
	if (effect_chain.is_valid()) {
		copy->set_effect_chain(effect_chain->duplicate());
	}
	return copy;
}

} // namespace godot
