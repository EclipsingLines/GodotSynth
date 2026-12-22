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
	write_index = 0;
	window_position = 0;
	peak = 0.0f;
}

void ResonatorEngine::note_start() {
	sounding = false;
	started = false;
	declick = last_output;
	// Every note starts from rest (and with the same noise), so there is nothing
	// extra to do for reset_phase_on_note.
	AudioStreamGeneratorEngine::note_start();
}

void ResonatorEngine::reset() {
	clear_state();
	sounding = false;
	started = false;
	last_output = 0.0f;
	declick = 0.0f;
	AudioStreamGeneratorEngine::reset();
}

// Fills the delay line with one period of the exciter: the pluck.
void ResonatorEngine::fill_string(const Ref<SynthNoteContext> &p_context) {
	// One pass of the loop: the period less the delay of the loop's filters.
	const int length = CLAMP((int)std::lround(delay.value), 2, LINE_SIZE - 1);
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

	// Repeat the period through the whole line, so a downward bend reads more of
	// the same string and not silence.
	for (int k = 0; k < LINE_SIZE; k++) {
		line[LINE_MASK - k] = scratch[length - 1 - (k % length)] * scale;
	}
	write_index = 0;
}

void ResonatorEngine::excite(const Ref<SynthNoteContext> &p_context) {
	SynthNoteContext *ctx = p_context.ptr();
	declick = last_output;
	clear_state();
	sounding = true;
	started = true;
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
	const double share = damping_share(read_parameter(RESONATOR_DAMPING, p_context));
	const float stiffness = read_parameter(RESONATOR_STIFFNESS, p_context);

	const double period = (double)sample_rate / (double)frequency;
	const double w = PI_2 / period;
	const double cos_w = std::cos(w);
	const double sin_w = std::sin(w);
	const double half = std::sin(0.5 * w);
	const double s = half * half;

	// Stiffness: all-pass sections that delay low partials more than high ones.
	// Their delay at DC is kept to a fraction of the period.
	const double longest = CLAMP(period / 16.0, 1.0, 12.0);
	const double dc_delay = 1.0 + (double)stiffness * (longest - 1.0);
	const double k = (1.0 - dc_delay) / (1.0 + dc_delay);
	const double allpass_delay = ALLPASS_SECTIONS * (1.0 - 2.0 * std::atan2(k * sin_w, 1.0 + k * cos_w) / w);
	const double allpass_group = ALLPASS_SECTIONS * (1.0 - k * k) / (1.0 + 2.0 * k * cos_w + k * k);

	// The damping one-pole takes `share` of the loss per round trip at the
	// fundamental; the loss depends on the round trip's group delay, which
	// depends on the pole, hence two passes.
	double pole = 0.0;
	double pole_delay = 0.0;
	double pole_group = 0.0;
	double gain = 0.0;
	double round_trip = period;
	for (int pass = 0; pass < 3; pass++) {
		round_trip = period - pole_delay + pole_group;
		gain = std::exp(-LN_1000 * round_trip / ((double)sample_rate * (double)decay_time));
		const double kept = std::max(std::pow(gain, share), 1.0e-3);
		const double q = (1.0 / (kept * kept) - 1.0) / (4.0 * s);
		pole = 2.0 * q / (2.0 * q + 1.0 + std::sqrt(4.0 * q + 1.0));
		pole_delay = std::atan2(pole * sin_w, 1.0 - pole * cos_w) / w;
		pole_group = (pole * cos_w - pole * pole) / (1.0 - 2.0 * pole * cos_w + pole * pole);
	}
	const double pole_magnitude = (1.0 - pole) / std::sqrt(1.0 - 2.0 * pole * cos_w + pole * pole);

	// Fractional delay: third-order Lagrange. Correct for its own phase delay at
	// the fundamental and measure its magnitude there.
	const double wanted = period - pole_delay - allpass_delay;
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
	double total = gain / (pole_magnitude * magnitude);
	if (releasing) {
		const double release_time = read_parameter(RESONATOR_RELEASE, p_context);
		const double extra = std::max(0.0, 1.0 / release_time - 1.0 / (double)decay_time);
		total = std::min(total, 0.999999) * std::exp(-LN_1000 * round_trip * extra / (double)sample_rate);
	}
	total = std::min(total, 0.999999);

	const float c = (float)std::sqrt(1.0 - k * k);
	window_length = (int)period + 8;
	if (p_snap) {
		delay.snap((float)length);
		loop_gain.snap((float)total);
		damping_pole.snap((float)pole);
		allpass_k.snap((float)k);
		allpass_c.snap(c);
	} else {
		const float inv = 1.0f / (float)mod_update_rate;
		delay.aim((float)length, smoothing, inv);
		// The read position moves at most half a sample per sample: a jump of
		// octaves becomes a short glide instead of a scan through the line.
		delay.limit_step(0.5f, (float)mod_update_rate);
		loop_gain.aim((float)total, smoothing, inv);
		damping_pole.aim((float)pole, smoothing, inv);
		allpass_k.aim((float)k, smoothing, inv);
		allpass_c.aim(c, smoothing, inv);
	}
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
	damping_state = out + pole * (damping_state - out);
	float value = damping_state;

	const float k = allpass_k.next();
	const float c = allpass_c.next();
	for (int i = 0; i < ALLPASS_SECTIONS; i++) {
		const float passed = k * value + c * allpass_state[i];
		allpass_state[i] = c * value - k * allpass_state[i];
		value = passed;
	}

	value *= loop_gain.next();
	// A guard for extreme modulation; a normal note stays within 1. Tiny values
	// are flushed to keep the CPU off denormals.
	value = CLAMP(value, -2.0f, 2.0f);
	if (std::fabs(value) < 1.0e-15f) {
		value = 0.0f;
		damping_state = 0.0f;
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
		p_context->start_release(p_context->get_absolute_time());
	}
	// The voice sets this once per block; a note ending inside a block must not
	// skip its effect tail.
	p_context->set_has_active_tail(get_tail_length() > 0.0f);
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
	const bool playable = !ctx->is_note_ready() && ctx->get_note() >= 0.0f;
	if (playable && (ctx->get_is_note_triggered() || (!started && !ctx->is_note_finished()))) {
		excite(context);
		ctx->set_is_note_triggered(false);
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

				const float semitones = ctx->get_note() - 69.0f + read_parameter(RESONATOR_PITCH, context);
				const float hertz = use_fast_pitch ? 440.0f * PitchHelper::fast_pitch_extended(semitones)
												   : 440.0f * std::pow(2.0f, semitones / 12.0f);
				// Range: see docs/engines.md.
				const double highest = mode == MODE_STRING ? sample_rate / 10.0 : sample_rate * 0.45;
				const double lowest = mode == MODE_STRING ? MAX(MIN_FREQUENCY, (double)sample_rate / (LINE_SIZE - 8)) : MIN_FREQUENCY;
				// Written so that a NaN note lands on the lowest frequency.
				frequency = (float)(hertz > lowest ? MIN((double)hertz, highest) : lowest);

				if (first) {
					exciter.start(ctx->get_note(), sample_rate, frequency, CLAMP(ctx->get_velocity(), 0.0f, 1.0f),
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
				if (first || enveloped) {
					amplitude.snap(level);
				} else {
					amplitude.aim(level, smoothing, 1.0f / (float)mod_update_rate);
				}

				// An envelope that has decayed to nothing leaves nothing to hear.
				if (enveloped && params[RESONATOR_AMPLITUDE]->get_mod_type() == MODULATION_ABSOLUTE &&
						!params[RESONATOR_AMPLITUDE]->get_invert_mod() && amplitude_envelope->get_sustain() <= 0.0f &&
						ctx->get_note_time() > amplitude_envelope->get_attack() + amplitude_envelope->get_decay() + 0.02f) {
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
