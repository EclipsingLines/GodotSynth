#include "drum_engine.h"
#include "../core/pitch_helper.h"
#include "../effects/effect_chain.h"
#include <algorithm>
#include <cmath>
#include <godot_cpp/core/class_db.hpp>

namespace godot {

namespace {

constexpr double LN_1000 = 6.907755278982137; // A decay of 60 dB.
constexpr float TAU_F = 6.283185307179586f;
constexpr float SILENCE = 3.16e-5f; // -90 dB: the hit has rung out.
constexpr float DECLICK_SECONDS = 0.002f;
constexpr float ATTACK_SECONDS = 0.0005f;
constexpr float CLAP_GAP_SECONDS = 0.01f;
constexpr int CLAP_BURSTS = 3;
constexpr float MAX_NOTE = 140.0f;
constexpr float MIN_NOTE = -10.0f;

struct ModelInfo {
	float note; // The natural note.
	float gain; // Brings every model to about the same peak.
	float ratios[SynthDrumEngine::OSCILLATORS]; // Hertz at the natural note.
};

constexpr ModelInfo MODELS[SynthDrumEngine::MODEL_COUNT] = {
	{ 36.0f, 0.70f, { 50.0f, 100.0f } }, // Kick
	{ 48.0f, 0.70f, { 180.0f, 331.0f } }, // Snare
	{ 60.0f, 2.0f, { 205.3f, 304.4f, 369.6f, 522.7f, 540.0f, 800.0f } }, // Closed hat
	{ 60.0f, 2.0f, { 205.3f, 304.4f, 369.6f, 522.7f, 540.0f, 800.0f } }, // Open hat
	{ 60.0f, 2.0f, {} }, // Clap
	{ 45.0f, 0.70f, { 110.0f, 165.0f } }, // Tom
	{ 60.0f, 0.70f, { 470.0f, 1710.0f } }, // Rimshot
	{ 60.0f, 0.70f, { 540.0f, 800.0f } }, // Cowbell
	{ 60.0f, 1.4f, { 243.0f, 351.0f, 439.0f, 587.0f, 724.0f, 863.0f } }, // Cymbal
};

// Above 0.9 the output bends and stays under 1.
float limit(float p_value) {
	const float size = std::fabs(p_value);
	if (size <= 0.9f) {
		return p_value;
	}
	const float held = 0.9f + 0.099f * std::tanh((size - 0.9f) * 10.0f);
	return p_value > 0.0f ? held : -held;
}

// sin(2 pi p) for a phase of 0..1: a parabola with one correction, within 0.1 %.
float fast_sine(float p_phase) {
	const float x = 1.0f - 2.0f * p_phase;
	const float y = 4.0f * x * (1.0f - std::fabs(x));
	return y + 0.225f * (y * std::fabs(y) - y);
}

// tanh by its continued fraction, held to 1 where that reaches it.
float fast_tanh(float p_value) {
	const float x = CLAMP(p_value, -3.0f, 3.0f);
	return x * (27.0f + x * x) / (27.0f + 9.0f * x * x);
}

// The polynomial correction of a step of a square wave (polyBLEP).
float blep(float p_phase, float p_increment) {
	if (p_phase < p_increment) {
		const float t = p_phase / p_increment;
		return t + t - t * t - 1.0f;
	}
	if (p_phase > 1.0f - p_increment) {
		const float t = (p_phase - 1.0f) / p_increment;
		return t * t + t + t + 1.0f;
	}
	return 0.0f;
}

} // namespace

void SynthDrumEngine::Filter::set(float p_hertz, float p_q, float p_sample_rate) {
	const float hertz = MIN(p_hertz, 0.45f * p_sample_rate);
	const float g = std::tan(0.5f * TAU_F * hertz / p_sample_rate);
	k = 1.0f / p_q;
	a1 = 1.0f / (1.0f + g * (g + k));
	a2 = g * a1;
	a3 = g * a2;
}

void SynthDrumEngine::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_model", "model"), &SynthDrumEngine::set_model);
	ClassDB::bind_method(D_METHOD("get_model"), &SynthDrumEngine::get_model);
	ClassDB::bind_method(D_METHOD("set_mod_update_rate", "rate"), &SynthDrumEngine::set_mod_update_rate);
	ClassDB::bind_method(D_METHOD("get_mod_update_rate"), &SynthDrumEngine::get_mod_update_rate);
	ClassDB::bind_method(D_METHOD("set_parameter", "name", "param"), &SynthDrumEngine::set_parameter);
	ClassDB::bind_method(D_METHOD("get_parameter", "name"), &SynthDrumEngine::get_parameter);
	ClassDB::bind_method(D_METHOD("get_parameters"), &SynthDrumEngine::get_parameters);
	// Resource.duplicate() copies properties only; this is the engine's own copy.
	ClassDB::bind_method(D_METHOD("clone"), &SynthDrumEngine::duplicate);

	BIND_ENUM_CONSTANT(MODEL_KICK);
	BIND_ENUM_CONSTANT(MODEL_SNARE);
	BIND_ENUM_CONSTANT(MODEL_CLOSED_HAT);
	BIND_ENUM_CONSTANT(MODEL_OPEN_HAT);
	BIND_ENUM_CONSTANT(MODEL_CLAP);
	BIND_ENUM_CONSTANT(MODEL_TOM);
	BIND_ENUM_CONSTANT(MODEL_RIMSHOT);
	BIND_ENUM_CONSTANT(MODEL_COWBELL);
	BIND_ENUM_CONSTANT(MODEL_CYMBAL);
}

SynthDrumEngine::SynthDrumEngine() {
}

SynthDrumEngine::~SynthDrumEngine() {
}

float SynthDrumEngine::get_natural_note(Model p_model) {
	return MODELS[CLAMP((int)p_model, 0, MODEL_COUNT - 1)].note;
}

void SynthDrumEngine::set_model(Model p_model) {
	const Model wanted = (Model)CLAMP((int)p_model, 0, MODEL_COUNT - 1);
	if (model != wanted) {
		model = wanted;
		clear_state();
		sounding = false;
	}
}

void SynthDrumEngine::set_parameter(const String &p_name, const Ref<ModulatedParameter> &p_param) {
	parameters[p_name] = p_param;
	refresh_note_start_params(parameters);
	if (p_name == "seed") {
		param_seed = p_param.ptr();
	}
	for (int i = 0; i < DRUM_PARAM_COUNT; i++) {
		if (p_name == DRUM_PARAMS[i].name) {
			params[i] = p_param.is_valid() ? p_param.ptr() : nullptr;
			const bool enveloped = p_param.is_valid() && Object::cast_to<ADSR>(p_param->get_mod_source().ptr()) != nullptr;
			envelopes[i] = enveloped ? p_param->get_mod_source_ptr() : nullptr;
		}
	}
}

Ref<ModulatedParameter> SynthDrumEngine::get_parameter(const String &p_name) const {
	if (parameters.has(p_name)) {
		return parameters[p_name];
	}
	return Ref<ModulatedParameter>();
}

Dictionary SynthDrumEngine::get_parameters() const {
	return parameters;
}

float SynthDrumEngine::read_parameter(DrumParam p_index, const Ref<SynthNoteContext> &p_context) const {
	const DrumParamInfo &info = DRUM_PARAMS[p_index];
	const float value = params[p_index] ? params[p_index]->get_value(p_context) : info.def;
	// Written so that NaN lands on the minimum.
	if (!(value > info.min)) {
		return info.min;
	}
	return value < info.max ? value : info.max;
}

void SynthDrumEngine::clear_state() {
	std::fill(phase, phase + OSCILLATORS, 0.0);
	envelope = body = click = sweep = 0.0f;
	band_filter.clear();
	high_filter.clear();
	air_filter.clear();
	click_state = 0.0f;
	dc_state = 0.0f;
}

void SynthDrumEngine::note_start() {
	sounding = false;
	started = false;
	cleared = false;
	declick = last_output;
	// Every hit starts from rest, so there is nothing extra to do for
	// reset_phase_on_note.
	AudioStreamGeneratorEngine::note_start();
}

void SynthDrumEngine::reset() {
	clear_state();
	sounding = false;
	started = false;
	cleared = false;
	hits = 0;
	forget_output();
	AudioStreamGeneratorEngine::reset();
}

void SynthDrumEngine::reset_realtime() {
	clear_state();
	sounding = false;
	cleared = true; // render() ends the note.
	forget_output();
	AudioStreamGeneratorEngine::reset_realtime();
}

void SynthDrumEngine::forget_output() {
	last_output = 0.0f;
	declick = 0.0f;
}

void SynthDrumEngine::strike(const Ref<SynthNoteContext> &p_context) {
	SynthNoteContext *ctx = p_context.ptr();
	declick = last_output;
	clear_state();
	sounding = true;
	started = true;
	cleared = false;
	samples = 0;
	gate_closed = false;
	time_origin = ctx->get_note_on_time();
	declick_coefficient = std::exp(-1.0f / (DECLICK_SECONDS * sample_rate));
	level_smoothing = 1.0f - std::exp(-(float)mod_update_rate / (DECLICK_SECONDS * sample_rate));
	dc_coefficient = 1.0f - std::exp(-TAU_F * 10.0f / sample_rate);
	noise_scale = std::sqrt(sample_rate / 44100.0f);

	// A "seed" control repeats a hit, whatever voice plays it. Without one the
	// same voice and hit number give the same noise, so offline renders repeat,
	// and the next hit of the voice differs.
	const float wanted = param_seed ? param_seed->get_base_value() : 0.0f;
	const bool seeded = wanted >= 1.0f;
	// The layers of a layered sound share a voice, but not this id.
	const uint64_t id = (uint64_t)(ctx->value_id != 0 ? ctx->value_id : ctx->get_voice_id());
	uint32_t seed = seeded
			? (uint32_t)MIN(wanted, 16777215.0f) + 0x9e3779b9u
			: ((uint32_t)id * 2654435761u) ^ ((uint32_t)(id >> 32) * 2246822519u) ^ (hits * 40503u + 0x9e3779b9u);
	seed ^= seed >> 16;
	seed *= 0x85ebca6bu;
	seed ^= seed >> 13;
	noise_state = seed != 0 ? seed : 1;
	hits++;
	// Random modulation sources repeat with the noise.
	ctx->note_seed = seeded ? noise_state : 0u;
	// What earlier hits left in the voice effects would change this one. Not
	// while one is still fading through them: that would click.
	if (seeded && declick == 0.0f && effect_chain.is_valid() && !effect_chain->has_input_tail()) {
		effect_chain.ptr()->reset_realtime();
	}

	const float struck = ctx->get_velocity();
	velocity = struck > 0.0f ? MIN(struck, 1.0f) : 0.0f;
	envelope = body = click = sweep = 1.0f;
	if (!(velocity > 0.0f)) {
		finish_note(ctx);
	}
}

void SynthDrumEngine::update_controls(const Ref<SynthNoteContext> &p_context, float p_note, bool p_fast_pitch, bool p_first) {
	const ModelInfo &info = MODELS[model];
	const float decay = read_parameter(DRUM_DECAY, p_context);
	// A soft hit is a little darker.
	const float tone_target = CLAMP(read_parameter(DRUM_TONE, p_context) - 0.25f * (1.0f - velocity), 0.0f, 1.0f);
	const float snap_target = read_parameter(DRUM_SNAP, p_context);
	const float drive_target = read_parameter(DRUM_DRIVE, p_context);
	const float sweep_amount = read_parameter(DRUM_SWEEP, p_context);
	const float amplitude = read_parameter(DRUM_AMPLITUDE, p_context);
	const float level_target = amplitude * velocity * info.gain;
	// What would step the sound moves over about 2 ms; a new hit is there at once.
	move(level, DRUM_AMPLITUDE, level_target, p_first);
	move(tone, DRUM_TONE, tone_target, p_first);
	move(snap, DRUM_SNAP, snap_target, p_first);
	move(drive, DRUM_DRIVE, drive_target, p_first);
	if (p_first) {
		apply_drive();
	}

	// An envelope on the amplitude that has released to nothing stays there.
	const ModulatedParameter *gain = params[DRUM_AMPLITUDE];
	if (is_enveloped(DRUM_AMPLITUDE) && p_context->is_note_off() && amplitude < 0.001f) {
		gate_closed = gain->get_mod_type() == MODULATION_ABSOLUTE && !gain->get_invert_mod() &&
				gain->get_mod_min() <= 0.0f && envelopes[DRUM_AMPLITUDE]->is_release_finished();
	}

	const float semitones = p_note - info.note + pitch_offset + read_parameter(DRUM_PITCH, p_context);

	// Nothing to recompute for a hit that is not being modulated.
	const float key[4] = { semitones, decay, tone.value, sweep_amount };
	if (p_first || !std::equal(key, key + 4, coefficient_key)) {
		std::copy(key, key + 4, coefficient_key);
		compute_coefficients(semitones, decay, sweep_amount, p_fast_pitch);
	}
}

bool SynthDrumEngine::is_enveloped(DrumParam p_index) const {
	return envelopes[p_index] != nullptr && params[p_index]->get_mod_source_ptr() == envelopes[p_index];
}

void SynthDrumEngine::move(Glide &r_glide, DrumParam p_index, float p_target, bool p_first) {
	const bool enveloped = is_enveloped(p_index);
	// What the parameter would be with its envelope at rest and at its top.
	const float low = enveloped ? params[p_index]->get_value_for(0.0f) : 0.0f;
	const float high = enveloped ? params[p_index]->get_value_for(1.0f) : 0.0f;
	const bool changed = low != r_glide.low || high != r_glide.high;
	r_glide.low = low;
	r_glide.high = high;
	if (p_first) {
		r_glide.snap(p_target);
	} else if (enveloped) {
		r_glide.follow(p_target, changed, level_smoothing, 1.0f / (float)mod_update_rate);
	} else {
		r_glide.aim(p_target, level_smoothing, 1.0f / (float)mod_update_rate);
	}
}

void SynthDrumEngine::apply_drive() {
	drive_gain = drive.value > 0.001f ? 6.0f * drive.value : 0.0f;
	// Full scale stays full scale.
	drive_scale = drive_gain > 0.0f ? 1.0f / fast_tanh(drive_gain) : 1.0f;
}

void SynthDrumEngine::compute_coefficients(float p_semitones, float p_decay, float p_sweep, bool p_fast_pitch) {
	const ModelInfo &info = MODELS[model];
	const float ratio = p_fast_pitch ? PitchHelper::fast_pitch_extended(p_semitones) : std::pow(2.0f, p_semitones / 12.0f);
	for (int i = 0; i < OSCILLATORS; i++) {
		increment[i] = CLAMP(info.ratios[i] * ratio / sample_rate, 0.0f, 0.45f);
	}

	const auto factor = [this](float p_seconds) {
		return (float)std::exp(-LN_1000 / ((double)p_seconds * (double)sample_rate));
	};
	envelope_factor = factor(p_decay);
	body_factor = envelope_factor;
	click_factor = factor(0.008f);
	sweep_factor = factor(0.1f);
	float click_hertz = 800.0f * std::pow(2.0f, 4.0f * tone.value);
	sweep_depth = 0.0f;

	switch (model) {
		case MODEL_KICK:
			sweep_depth = 6.0f * p_sweep;
			break;
		case MODEL_TOM:
			sweep_depth = 1.2f * p_sweep;
			sweep_factor = factor(0.25f);
			click_factor = factor(0.03f);
			break;
		case MODEL_SNARE:
			sweep_depth = 0.8f * p_sweep;
			sweep_factor = factor(0.05f);
			body_factor = factor(0.6f * p_decay);
			band_filter.set(1800.0f * std::pow(2.0f, 2.0f * tone.value), 0.6f, sample_rate);
			high_filter.set(900.0f, 0.7f, sample_rate);
			break;
		case MODEL_CLOSED_HAT:
		case MODEL_OPEN_HAT: {
			const float centre = 6000.0f * std::pow(2.0f, 1.2f * tone.value);
			band_filter.set(centre, 0.9f, sample_rate);
			high_filter.set(0.75f * centre, 0.7f, sample_rate);
		} break;
		case MODEL_CYMBAL:
			body_factor = factor(0.35f * p_decay);
			band_filter.set(3000.0f * std::pow(2.0f, 1.2f * tone.value), 0.8f, sample_rate);
			high_filter.set(2500.0f, 0.7f, sample_rate);
			air_filter.set(7000.0f * std::pow(2.0f, tone.value), 0.7f, sample_rate);
			break;
		case MODEL_CLAP:
			band_filter.set(900.0f * std::pow(2.0f, 1.6f * tone.value), 1.6f, sample_rate);
			click_factor = factor(0.015f);
			break;
		case MODEL_COWBELL:
			band_filter.set(700.0f * std::pow(2.0f, 2.0f * tone.value), 1.2f, sample_rate);
			click_factor = factor(0.04f);
			break;
		case MODEL_RIMSHOT:
			click_factor = factor(0.006f);
			break;
		default:
			break;
	}
	click_coefficient = 1.0f - std::exp(-TAU_F * MIN(click_hertz, 0.45f * sample_rate) / sample_rate);
}

float SynthDrumEngine::next_noise() {
	noise_state ^= noise_state << 13;
	noise_state ^= noise_state >> 17;
	noise_state ^= noise_state << 5;
	return ((float)(noise_state >> 8) * (2.0f / 16777215.0f) - 1.0f) * noise_scale;
}

float SynthDrumEngine::square(int p_index) {
	const float step = increment[p_index];
	const float at = (float)phase[p_index];
	float value = at < 0.5f ? 1.0f : -1.0f;
	value += blep(at, step);
	value -= blep(at < 0.5f ? at + 0.5f : at - 0.5f, step);
	phase[p_index] += step;
	if (phase[p_index] >= 1.0) {
		phase[p_index] -= 1.0;
	}
	return value;
}

float SynthDrumEngine::sine(int p_index, float p_bend) {
	const float value = fast_sine((float)phase[p_index]);
	phase[p_index] += MIN(increment[p_index] * p_bend, 0.45f);
	if (phase[p_index] >= 1.0) {
		phase[p_index] -= 1.0;
	}
	return value;
}

// Soft drive of a source, before its envelope, so that it leaves the decay alone.
float SynthDrumEngine::driven(float p_value) const {
	return drive_gain > 0.0f ? fast_tanh(drive_gain * p_value) * drive_scale : p_value;
}

float SynthDrumEngine::next_sample() {
	float out = 0.0f;
	const float bend = 1.0f + sweep_depth * sweep;
	const float share = snap.value;
	const float colour = tone.value;
	if (drive.step != 0.0f || (samples % mod_update_rate == 0 && envelopes[DRUM_DRIVE] != nullptr)) {
		apply_drive();
	}

	switch (model) {
		case MODEL_KICK:
		case MODEL_TOM: {
			const float fundamental = sine(0, bend);
			const float second = sine(1, bend);
			const float overtone = model == MODEL_KICK ? 0.2f * colour : 0.35f * colour;
			click_state += click_coefficient * (next_noise() - click_state);
			out = driven((fundamental + overtone * second) / (1.0f + 0.5f * overtone)) * envelope +
					0.7f * share * click_state * click;
		} break;
		case MODEL_SNARE: {
			const float modes = 0.65f * sine(0, bend) + 0.35f * sine(1, bend);
			band_filter.process(next_noise());
			high_filter.process(band_filter.band);
			out = (1.0f - 0.8f * share) * driven(modes) * body + (0.2f + 0.8f * share) * driven(0.9f * high_filter.high) * envelope;
		} break;
		case MODEL_CLOSED_HAT:
		case MODEL_OPEN_HAT: {
			float metal = 0.0f;
			for (int i = 0; i < OSCILLATORS; i++) {
				metal += square(i);
			}
			band_filter.process((1.0f - share) * metal * 0.4f + share * 0.8f * next_noise());
			high_filter.process(band_filter.band);
			out = driven(high_filter.high) * envelope;
		} break;
		case MODEL_CYMBAL: {
			float metal = 0.0f;
			for (int i = 0; i < OSCILLATORS; i++) {
				metal += square(i);
			}
			const float source = (1.0f - share) * metal * 0.3f + share * 0.6f * next_noise();
			band_filter.process(source);
			high_filter.process(band_filter.band);
			air_filter.process(source);
			out = driven(high_filter.high) * envelope + 0.6f * driven(air_filter.high) * body;
		} break;
		case MODEL_CLAP: {
			// Bursts, then the tail, which starts the decay.
			const int64_t gap = (int64_t)(CLAP_GAP_SECONDS * sample_rate);
			if (samples > 0 && samples < CLAP_BURSTS * gap && samples % gap == 0) {
				click = 1.0f;
			}
			band_filter.process(next_noise());
			const int64_t tail_start = CLAP_BURSTS * gap;
			float gain = click * (0.4f + 0.6f * share);
			if (samples >= tail_start) {
				const float rise = MIN((float)(samples - tail_start) / (0.001f * sample_rate), 1.0f);
				gain += rise * (1.0f - 0.6f * share) * envelope;
			}
			out = driven(1.1f * band_filter.band) * gain;
		} break;
		case MODEL_RIMSHOT: {
			const float modes = (1.0f - 0.6f * tone.value) * sine(0, 1.0f) + (0.4f + 0.6f * tone.value) * sine(1, 1.0f);
			click_state += click_coefficient * (next_noise() - click_state);
			out = driven(0.7f * modes) * envelope + 0.8f * share * click_state * click;
		} break;
		case MODEL_COWBELL: {
			band_filter.process(0.5f * (square(0) + square(1)));
			out = driven(1.2f * band_filter.band) * envelope * (1.0f + 1.5f * share * click) / (1.0f + 1.5f * share);
		} break;
		default:
			break;
	}

	const float attack = ATTACK_SECONDS * sample_rate;
	if ((float)samples < attack) {
		out *= (float)samples / attack;
	}
	out *= level.value;
	level.advance();
	tone.advance();
	snap.advance();
	drive.advance();
	// No DC is left.
	dc_state += dc_coefficient * (out - dc_state);
	out = limit(out - dc_state);

	// The clap's decay starts with its tail.
	const bool waiting = model == MODEL_CLAP && samples < (int64_t)(CLAP_BURSTS * (int64_t)(CLAP_GAP_SECONDS * sample_rate));
	if (!waiting) {
		envelope *= envelope_factor;
	}
	body *= body_factor;
	click *= click_factor;
	sweep *= sweep_factor;
	// Tiny values are dropped to keep the CPU off denormals.
	body = body < 1.0e-9f ? 0.0f : body;
	click = click < 1.0e-9f ? 0.0f : click;
	sweep = sweep < 1.0e-9f ? 0.0f : sweep;

	const bool shut = gate_closed && std::fabs(level.value) < SILENCE;
	if (((!waiting && envelope < SILENCE) || shut) && std::fabs(dc_state) < SILENCE) {
		sounding = false;
	}
	return out;
}

// The hit is over: end the note through the context's states.
void SynthDrumEngine::finish_note(SynthNoteContext *p_context) {
	sounding = false;
	if (p_context->get_is_note_on()) {
		// Not a release: in mono and legato the held notes end with the hit,
		// rather than being played again while its effects ring.
		p_context->end_note();
	}
	// The voice sets this once per block; a note ending inside a block must not
	// skip its effect tail.
	p_context->set_has_active_tail(has_effects());
	p_context->update_amplitude(0.0f);
}

PackedFloat32Array SynthDrumEngine::process_block(int buffer_size, const Ref<SynthNoteContext> &context, const bool &use_fast_pitch) {
	PackedFloat32Array output_buffer;
	if (buffer_size <= 0) {
		return output_buffer;
	}
	output_buffer.resize(buffer_size);
	render(output_buffer.ptrw(), buffer_size, context, use_fast_pitch);
	return output_buffer;
}

void SynthDrumEngine::render(float *out, int frames, const Ref<SynthNoteContext> &context, bool use_fast_pitch) {
	if (!context.is_valid()) {
		std::fill(out, out + frames, 0.0f);
		return;
	}
	SynthNoteContext *ctx = context.ptr();
	const float raw_note = ctx->get_note();
	const float note = raw_note > MIN_NOTE ? MIN(raw_note, MAX_NOTE) : MIN_NOTE; // NaN too.
	if (!ctx->is_note_ready() && (ctx->get_is_note_triggered() || (!started && !ctx->is_note_finished()))) {
		strike(context);
		ctx->set_is_note_triggered(false);
	}
	if (cleared && started) {
		cleared = false;
		finish_note(ctx);
	}
	// A note-off does not end a hit: while it rings, a released note must not
	// run into the context's release limit and count as finished.
	if (sounding) {
		ctx->set_has_active_tail(true);
	}

	EffectChain *chain = effect_chain.is_valid() ? effect_chain.ptr() : nullptr;
	const double seconds_per_sample = 1.0 / (double)sample_rate;

	for (int i = 0; i < frames; i++) {
		float sample = 0.0f;
		if (started) {
			ctx->update_time(time_origin + (double)samples * seconds_per_sample);
		}
		// Ended from outside (a dropped note): stop on this very sample.
		if (sounding && ctx->is_note_finished()) {
			sounding = false;
		}
		if (sounding) {
			if (samples % mod_update_rate == 0) {
				update_controls(context, note, use_fast_pitch, samples == 0);
				// A released hit more than 60 dB down counts as ringing out: a new
				// note takes its voice first, and it is not counted as stolen.
				ctx->update_amplitude(envelope);
			}
			sample = next_sample();
			if (!sounding) {
				finish_note(ctx);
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

Ref<AudioStreamGeneratorEngine> SynthDrumEngine::duplicate() const {
	Ref<SynthDrumEngine> copy = memnew(SynthDrumEngine);
	copy->set_model(model);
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
