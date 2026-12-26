#include "sample_engine.h"
#include "../core/output_stage.h"
#include "../effects/effect_chain.h"
#include <algorithm>
#include <cmath>
#include <godot_cpp/core/class_db.hpp>

namespace godot {

namespace {

constexpr float PI_F = 3.14159265358979f;
constexpr float FADE_SECONDS = 0.001f; // At a start mid-wave and an end that is not zero.
constexpr float STEAL_FADE_SECONDS = 0.003f;
constexpr double MAX_STEP = 4096.0; // Frames of the file a sample.

} // namespace

void SynthSampleEngine::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_mod_update_rate", "rate"), &SynthSampleEngine::set_mod_update_rate);
	ClassDB::bind_method(D_METHOD("get_mod_update_rate"), &SynthSampleEngine::get_mod_update_rate);
	ClassDB::bind_method(D_METHOD("set_parameter", "name", "param"), &SynthSampleEngine::set_parameter);
	ClassDB::bind_method(D_METHOD("get_parameter", "name"), &SynthSampleEngine::get_parameter);
	ClassDB::bind_method(D_METHOD("get_parameters"), &SynthSampleEngine::get_parameters);
	// Resource.duplicate() copies properties only; this is the engine's own copy.
	ClassDB::bind_method(D_METHOD("clone"), &SynthSampleEngine::duplicate);
}

SynthSampleEngine::SynthSampleEngine() {
	held.instantiate();
}

SynthSampleEngine::~SynthSampleEngine() {
}

void SynthSampleEngine::set_settings(const Settings &p_settings) {
	settings = p_settings;
	build_window();
	set_up_loop();
	start_zero_wanted = end_fade_wanted = false;
	const SampleData *data = settings.data.get();
	if (data) {
		const int first = settings.reverse ? data->frames - 1 : 0;
		const int final = data->frames - 1 - first;
		start_zero_wanted = data->left[first] != 0.0f || (data->is_stereo() && data->right[first] != 0.0f);
		end_fade_wanted = data->left[final] != 0.0f || (data->is_stereo() && data->right[final] != 0.0f);
	}
}

// Godot's loop, for a stream with these points: after `loop_end` comes
// `loop_begin + 1`, so the period is loop_end - loop_begin. A loop to the end of
// the file has no frame at loop_end: it then starts at loop_begin itself.
void SynthSampleEngine::set_up_loop() {
	loop = Loop();
	const SampleData *data = settings.data.get();
	// A one-shot plays through once.
	if (!data || settings.one_shot || settings.loop_mode == LOOP_OFF) {
		return;
	}
	Loop::Kind kind = settings.loop_mode == LOOP_PINGPONG ? Loop::PINGPONG : Loop::FORWARD;
	int begin = settings.loop_begin;
	int end = settings.loop_end;
	if (settings.loop_mode == LOOP_FROM_FILE) {
		switch (settings.file_loop) {
			case AudioStreamWAV::LOOP_FORWARD:
				break;
			case AudioStreamWAV::LOOP_PINGPONG:
				kind = Loop::PINGPONG;
				break;
			case AudioStreamWAV::LOOP_BACKWARD:
				kind = Loop::BACKWARD;
				break;
			default:
				return;
		}
		begin = settings.file_loop_begin;
		end = settings.file_loop_end;
	}
	const int count = data->frames;
	begin = MAX(begin, 0);
	end = end <= 0 ? count : MIN(end, count);
	if (begin >= end) {
		return;
	}
	const bool whole = end >= count;
	loop.kind = kind == Loop::PINGPONG && whole ? Loop::MIRROR : kind;
	loop.length = end - begin;
	loop.last = whole ? count - 1 : end;
	if (settings.reverse) {
		// The same frames of the file, met from the other side.
		const int lowest = loop.kind == Loop::PINGPONG ? loop.last - loop.length : loop.last - loop.length + 1;
		loop.last = count - 1 - lowest;
	}
}

// Which frame of the file, in the direction played, is the p_frame-th heard.
int SynthSampleEngine::frame(int64_t p_frame) const {
	const int count = settings.data->frames;
	if (p_frame < 0) {
		return 0;
	}
	if (loop.kind == Loop::NONE) {
		return (int)MIN(p_frame, (int64_t)count - 1);
	}
	const int64_t last = loop.last;
	const int64_t length = loop.length;
	if (p_frame <= last) {
		return (int)p_frame;
	}
	const int64_t past = p_frame - last;
	switch (loop.kind) {
		case Loop::FORWARD:
			return (int)(last - length + 1 + (past - 1) % length);
		case Loop::PINGPONG: {
			const int64_t at = past % (2 * length);
			return (int)(at <= length ? last - at : last - 2 * length + at);
		}
		case Loop::MIRROR: {
			const int64_t at = (past - 1) % (2 * length);
			return (int)(at < length ? last - at : last - 2 * length + 1 + at);
		}
		default:
			return (int)(last - past % length);
	}
}

// 4-point Hermite (Catmull-Rom) between p_frame and the next one heard. At
// p_t 0 it is exactly the frame.
float SynthSampleEngine::read(const float *p_data, int64_t p_frame, float p_t) const {
	const int count = settings.data->frames;
	const bool reverse = settings.reverse;
	const auto at = [&](int64_t p_index) {
		const int i = frame(p_index);
		return p_data[reverse ? count - 1 - i : i];
	};
	const float y1 = at(p_frame);
	if (p_t == 0.0f) {
		return y1;
	}
	const float y0 = at(p_frame - 1);
	const float y2 = at(p_frame + 1);
	const float y3 = at(p_frame + 2);
	const float c1 = 0.5f * (y2 - y0);
	const float c2 = y0 - 2.5f * y1 + 2.0f * y2 - 0.5f * y3;
	const float c3 = 0.5f * (y3 - y0) + 1.5f * (y1 - y2);
	return ((c3 * p_t + c2) * p_t + c1) * p_t + y1;
}

void SynthSampleEngine::set_parameter(const String &p_name, const Ref<ModulatedParameter> &p_param) {
	parameters[p_name] = p_param;
	refresh_note_start_params(parameters);
	if (p_name == "seed") {
		param_seed = p_param.ptr();
	}
	for (int i = 0; i < SAMPLE_PARAM_COUNT; i++) {
		if (p_name == SAMPLE_PARAMS[i].name) {
			params[i] = p_param.is_valid() ? p_param.ptr() : nullptr;
		}
	}
	const ModulatedParameter *spreading = params[SAMPLE_GRAIN_SPREAD];
	wide = spreading && (spreading->get_base_value() > 0.0f || spreading->get_mod_source_ptr() != nullptr);
}

Ref<ModulatedParameter> SynthSampleEngine::get_parameter(const String &p_name) const {
	if (parameters.has(p_name)) {
		return parameters[p_name];
	}
	return Ref<ModulatedParameter>();
}

Dictionary SynthSampleEngine::get_parameters() const {
	return parameters;
}

float SynthSampleEngine::read_parameter(SampleParam p_index, const Ref<SynthNoteContext> &p_context) const {
	const SampleParamInfo &info = SAMPLE_PARAMS[p_index];
	const float value = params[p_index] ? params[p_index]->get_value(p_context) : info.def;
	if (OutputStage::is_non_finite(value)) {
		// A broken amplitude is silence, a broken anything else its default.
		return p_index == SAMPLE_AMPLITUDE ? 0.0f : info.def;
	}
	return CLAMP(value, info.min, info.max);
}

const Ref<SynthNoteContext> &SynthSampleEngine::seen_by_parameters(const Ref<SynthNoteContext> &p_context) {
	if (!plays_once() && stop_left == 0) {
		return p_context;
	}
	held->follow_held(*p_context.ptr());
	return held;
}

void SynthSampleEngine::start_note(SynthNoteContext *p_context) {
	// What still sounds dies away by itself; the new note starts from rest.
	fade_out_note();
	ending.reset();
	held->reset();
	samples = 0;
	counter = 0;
	position = 0.0;
	step = step_change = 0.0;
	level = level_step = 0.0f;
	fade_in = 0;
	was_note_on = false;
	fresh = true;
	sounding = true;
	stop_left = stop_length = 0;
	note_off_ignored = false;

	// Nothing here is random, but random modulation sources are: a "seed"
	// control repeats them, whatever voice plays the note.
	const float wanted = param_seed ? param_seed->get_base_value() : 0.0f;
	const bool seeded = wanted >= 1.0f;
	p_context->note_seed = seeded ? (uint32_t)MIN(wanted, 16777215.0f) + 0x9e3779b9u : 0u;
	if (settings.granular) {
		// Without a seed, the same voice and note number draw the same, so that
		// offline renders repeat.
		const uint64_t id = (uint64_t)(p_context->value_id != 0 ? p_context->value_id : p_context->get_voice_id());
		start_grains(seeded
						? p_context->note_seed
						: ((uint32_t)id * 2654435761u) ^ ((uint32_t)(id >> 32) * 2246822519u) ^ (notes * 40503u + 0x6a09e667u));
	}
	notes++;
	if (seeded && fade_frames == 0 && effect_chain.is_valid()) {
		effect_chain.ptr()->reset_for_seed();
	}
}

void SynthSampleEngine::update_controls(const Ref<SynthNoteContext> &p_context) {
	SynthNoteContext *ctx = p_context.ptr();
	const float inv_period = 1.0f / (float)mod_update_rate;
	const Ref<SynthNoteContext> &seen = seen_by_parameters(p_context);

	const float amplitude = read_parameter(SAMPLE_AMPLITUDE, seen);
	ending.judge(seen.ptr(), params[SAMPLE_AMPLITUDE], amplitude, sample_rate);
	if (ending.is_ended()) {
		ctx->end_note();
		return;
	}
	const float velocity = ctx->get_note() >= 0.0f && ctx->get_velocity() > 0.0f ? MIN(ctx->get_velocity(), 1.0f) : 0.0f;
	const float target = amplitude * velocity;

	float note = ctx->get_note();
	note = OutputStage::is_non_finite(note) ? 69.0f : CLAMP(note, -12.0f, 140.0f);
	note += pitch_offset + glide_offset + read_parameter(SAMPLE_PITCH, seen);
	if (OutputStage::is_non_finite(note)) {
		note = 69.0f;
	}
	ctx->set_sounding_note(note);
	const double ratio = std::pow(2.0, ((double)note - settings.root_note) / 12.0);
	const double wanted = MIN(ratio * settings.file_rate / (double)sample_rate, MAX_STEP);

	double head_wanted = 0.0;
	if (settings.granular) {
		head_wanted = (double)read_parameter(SAMPLE_SPEED, seen) * settings.file_rate / (double)sample_rate;
		grain_position = read_parameter(SAMPLE_POSITION, seen);
		grain_seconds = read_parameter(SAMPLE_GRAIN_SIZE, seen);
		overlap = read_parameter(SAMPLE_OVERLAP, seen);
		spray = read_parameter(SAMPLE_SPRAY, seen);
		pitch_spray = read_parameter(SAMPLE_PITCH_SPRAY, seen);
		spread = read_parameter(SAMPLE_GRAIN_SPREAD, seen);
	}

	if (fresh) {
		const float start = read_parameter(SAMPLE_START, seen);
		const int count = settings.data->frames;
		int first = CLAMP((int)(start * (float)count), 0, count - 1);
		// Backwards, `start` counts from the end.
		const bool backwards = head_wanted < 0.0;
		if (backwards) {
			first = count - 1 - first;
		}
		position = first;
		// A start in the middle of a wave must not click.
		bool mid_wave = first > 0 || (settings.reverse && start_zero_wanted);
		// Grains that do not all begin at the first frame start mid-wave too.
		mid_wave = mid_wave || (settings.granular && (grain_position != 0.0f || spray > 0.0f));
		fade_in = mid_wave ? MAX((int)(FADE_SECONDS * sample_rate), 1) : 0;
		step = wanted;
		step_change = 0.0;
		level = target;
		level_step = 0.0f;
		fresh = false;
		if (settings.granular) {
			head_step = head_wanted;
			head_step_change = 0.0;
			// As if the stream had been running: the note begins at its full
			// level, and with all grains at one place.
			const double length = grain_length(step);
			const double hop = length / overlap;
			for (int k = 1; k * hop < length && k < GRAINS; k++) {
				spawn_grain((int)(k * hop + 0.5), true);
			}
			next_grain = 0.0;
		}
		return;
	}
	head_step_change = (head_wanted - head_step) * inv_period;
	step_change = (wanted - step) * inv_period;
	level_step = (target - level) * inv_period;
}

bool SynthSampleEngine::next_frame(float &r_left, float &r_right) {
	if (settings.granular) {
		return next_grains(r_left, r_right);
	}
	const SampleData *data = settings.data.get();
	const double end = data->frames - 1;
	if (loop.kind == Loop::NONE && position > end) {
		return false;
	}
	const int64_t whole = (int64_t)position;
	const float t = (float)(position - (double)whole);
	float gain = level;
	if (samples < fade_in) {
		gain *= (float)samples / (float)fade_in;
	}
	if (loop.kind == Loop::NONE && end_fade_wanted) {
		const double left = (end - position) / MAX(step, 1.0e-9);
		// At most a quarter of the file, so that a click keeps its level.
		const double length = MIN((double)(FADE_SECONDS * sample_rate), 0.25 * data->frames / MAX(step, 1.0e-9));
		if (length >= 1.0 && left < length) {
			gain *= (float)(left / length);
		}
	}
	r_left = read(data->left.data(), whole, t) * gain;
	r_right = data->is_stereo() ? read(data->right.data(), whole, t) * gain : r_left;
	position += step;
	step += step_change;
	level += level_step;
	return true;
}

void SynthSampleEngine::next_fade_frame(float &r_left, float &r_right) {
	if (fade_frames == 0) {
		return;
	}
	r_left += fade_left[fade_start];
	r_right += fade_right[fade_start];
	fade_left[fade_start] = 0.0f;
	fade_right[fade_start] = 0.0f;
	fade_start = (fade_start + 1) % FADE_CAPACITY;
	fade_frames--;
}

PackedFloat32Array SynthSampleEngine::process_block(int buffer_size, const Ref<SynthNoteContext> &context, const bool &use_fast_pitch) {
	PackedFloat32Array output_buffer;
	if (buffer_size <= 0) {
		return output_buffer;
	}
	output_buffer.resize(buffer_size);
	render(output_buffer.ptrw(), buffer_size, context, use_fast_pitch);
	return output_buffer;
}

void SynthSampleEngine::render(float *out, int frames, const Ref<SynthNoteContext> &context, bool use_fast_pitch) {
	render_sides(out, nullptr, frames, context);
}

void SynthSampleEngine::render_stereo(float *left, float *right, int frames, const Ref<SynthNoteContext> &context, bool use_fast_pitch) {
	render_sides(left, right, frames, context);
}

// With `right` null the two sides are mixed into `left`.
void SynthSampleEngine::render_sides(float *left, float *right, int frames, const Ref<SynthNoteContext> &context) {
	if (!context.is_valid()) {
		std::fill(left, left + frames, 0.0f);
		if (right) {
			std::fill(right, right + frames, 0.0f);
		}
		return;
	}
	SynthNoteContext *ctx = context.ptr();
	// note_on again on the same context is a new note.
	if (ctx->get_is_note_triggered()) {
		start_note(ctx);
	}
	// A release or a changed number takes effect at once, not at the next update.
	// Not for a one-shot, which does not know of its release.
	bool update_now = !plays_once() && ctx->get_is_note_on() != was_note_on;
	was_note_on = ctx->get_is_note_on();
	const int heeded = settings.granular ? SAMPLE_PARAM_COUNT : SAMPLE_PLAIN_PARAM_COUNT;
	for (int i = 0; i < heeded; i++) {
		const float base = params[i] ? params[i]->get_base_value() : 0.0f;
		update_now = update_now || base != last_bases[i];
		last_bases[i] = base;
	}
	// A one-shot goes on after its note-off, for as long as the file is.
	const bool once = plays_once();
	if (settings.one_shot) {
		// The note-off that was ignored counts now. The envelope may be long
		// past its release, so the engine fades by itself.
		if (!once && note_off_ignored && stop_left == 0) {
			stop_left = stop_length = MAX((int)(NoteEnding::FADE_SECONDS * sample_rate), 1);
		}
		note_off_ignored = once && sounding && !ctx->get_is_note_on();
		ctx->rings_on = (once || stop_left > 0) && sounding && !ending.is_ended() && settings.data;
		if (ctx->rings_on) {
			ctx->set_has_active_tail(true);
		}
	}

	EffectChain *chain = effect_chain.is_valid() ? effect_chain.ptr() : nullptr;
	const double seconds_per_sample = 1.0 / (double)sample_rate;
	double time = ctx->get_absolute_time();

	for (int i = 0; i < frames; i++) {
		ctx->update_time(time);
		time += seconds_per_sample;
		if (ctx->is_note_finished()) {
			ending.set_ended();
		}
		// Nothing to play: the note is over at once.
		if (!settings.data && sounding && !ctx->is_note_ready()) {
			ending.set_ended();
			ctx->end_note();
		}
		float l = 0.0f;
		float r = 0.0f;
		if (sounding && !ending.is_ended() && settings.data) {
			// A glide moves in control periods, counted from its start.
			if (glide_frames > 0) {
				if (glide_pos % mod_update_rate == 0 || glide_pos >= glide_frames) {
					if (glide_pos >= glide_frames) {
						glide_offset = 0.0f;
						glide_frames = 0;
					} else {
						glide_offset = glide_from * (float)(1.0 - (double)glide_pos / (double)glide_frames);
					}
					ctx->set_glide_offset(glide_offset);
					update_now = true;
				}
				glide_pos++;
			}
			if (counter == 0 || update_now) {
				update_now = false;
				update_controls(context);
				counter = mod_update_rate;
			}
			counter--;
			if (!ending.is_ended()) {
				float gain = ending.next_gain(once || stop_left > 0 ? held.ptr() : ctx);
				bool over = false;
				if (stop_left > 0) {
					gain *= (float)stop_left / (float)stop_length;
					over = --stop_left == 0;
				}
				if (!ending.is_ended() && next_frame(l, r)) {
					l *= gain;
					r *= gain;
					samples++;
					if (over) {
						ending.set_ended();
						ctx->end_note();
					}
				} else {
					// The end of the file, or of the note-off fade.
					l = r = 0.0f;
					ending.set_ended();
					ctx->end_note();
				}
			}
		}
		next_fade_frame(l, r);
		if (right) {
			if (chain) {
				chain->process_stereo(l, r, context);
			}
			left[i] = l;
			right[i] = r;
		} else {
			float sample = is_stereo() ? 0.5f * (l + r) : l;
			if (chain) {
				sample = chain->process_sample(sample, context);
			}
			left[i] = sample;
		}
	}
	ctx->set_absolute_time(time);
	if (ctx->rings_on && ending.is_ended()) {
		ctx->rings_on = false;
		ctx->set_has_active_tail(has_effects());
	}
}

void SynthSampleEngine::fade_out_note() {
	if (!sounding || ending.is_ended() || samples == 0 || level == 0.0f || !settings.data) {
		return;
	}
	// The recording plays on for a few milliseconds, pitch and level held, under
	// a raised cosine that starts at 1 with no slope.
	const int length = CLAMP((int)(STEAL_FADE_SECONDS * sample_rate), 1, (int)FADE_CAPACITY);
	step_change = 0.0;
	head_step_change = 0.0;
	level_step = 0.0f;
	for (int i = 0; i < length; i++) {
		float l = 0.0f;
		float r = 0.0f;
		if (!next_frame(l, r)) {
			break;
		}
		samples++;
		float weight = 0.5f + 0.5f * std::cos(PI_F * (float)i / (float)length);
		if (stop_length > 0) {
			weight *= (float)MAX(stop_left - i, 0) / (float)stop_length;
		}
		const int at = (fade_start + i) % FADE_CAPACITY;
		fade_left[at] += l * weight;
		fade_right[at] += r * weight;
	}
	fade_frames = MAX(fade_frames, length);
	level = 0.0f;
	sounding = false;
}

void SynthSampleEngine::forget_output() {
	std::fill(fade_left, fade_left + FADE_CAPACITY, 0.0f);
	std::fill(fade_right, fade_right + FADE_CAPACITY, 0.0f);
	fade_start = 0;
	fade_frames = 0;
	level = 0.0f;
}

void SynthSampleEngine::reset() {
	forget_output();
	sounding = false;
	notes = 0;
	AudioStreamGeneratorEngine::reset();
}

void SynthSampleEngine::reset_realtime() {
	forget_output();
	level_step = 0.0f;
	spread_gain_step = 0.0f;
	counter = 0;
	AudioStreamGeneratorEngine::reset_realtime();
}

Ref<AudioStreamGeneratorEngine> SynthSampleEngine::duplicate() const {
	Ref<SynthSampleEngine> copy = memnew(SynthSampleEngine);
	copy->set_settings(settings); // The buffer is shared.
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
