#include "synth_offline_mixer.h"
#include "audio_stream_generator_engine.h"
#include "engine_factory.h"
#include "modulated_parameter.h"
#include "output_stage_report.h"
#include "synth_configuration.h"
#include "synth_voice.h"
#include <algorithm>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {

void SynthOfflineMixer::_bind_methods() {
	ClassDB::bind_method(D_METHOD("init", "sample_rate"), &SynthOfflineMixer::init);
	ClassDB::bind_method(D_METHOD("add_track", "config", "polyphony", "steal_policy"), &SynthOfflineMixer::add_track, DEFVAL(16), DEFVAL(0));
	ClassDB::bind_method(D_METHOD("set_track_tuning", "track", "tuning"), &SynthOfflineMixer::set_track_tuning);
	ClassDB::bind_method(D_METHOD("schedule_note", "track", "note", "velocity", "on_frame", "off_frame", "controls"), &SynthOfflineMixer::schedule_note, DEFVAL(Dictionary()));
	ClassDB::bind_method(D_METHOD("get_last_note"), &SynthOfflineMixer::get_last_note);
	ClassDB::bind_method(D_METHOD("schedule_note_expression", "track", "context", "slot", "value", "frame", "ramp_frames"), &SynthOfflineMixer::schedule_note_expression, DEFVAL(0));
	ClassDB::bind_method(D_METHOD("schedule_note_bend", "track", "context", "semitones", "frame", "ramp_frames"), &SynthOfflineMixer::schedule_note_bend, DEFVAL(0));
	ClassDB::bind_method(D_METHOD("schedule_parameter", "track", "name", "value", "frame"), &SynthOfflineMixer::schedule_parameter);
	ClassDB::bind_method(D_METHOD("schedule_parameter_ramp", "track", "name", "value", "frame", "ramp_frames"), &SynthOfflineMixer::schedule_parameter_ramp);
	ClassDB::bind_method(D_METHOD("schedule_macro", "track", "name", "value", "frame"), &SynthOfflineMixer::schedule_macro);
	ClassDB::bind_method(D_METHOD("get_ramp_overflow_count"), &SynthOfflineMixer::get_ramp_overflow_count);
	ClassDB::bind_method(D_METHOD("schedule_gain_ramp", "track", "gain", "frame", "ramp_frames", "stage"), &SynthOfflineMixer::schedule_gain_ramp, DEFVAL(0));
	ClassDB::bind_method(D_METHOD("schedule_pitch_scale_ramp", "track", "scale", "frame", "ramp_frames"), &SynthOfflineMixer::schedule_pitch_scale_ramp);
	ClassDB::bind_method(D_METHOD("schedule_silence", "track", "frame"), &SynthOfflineMixer::schedule_silence);
	ClassDB::bind_method(D_METHOD("schedule_master_effects", "track", "chain", "frame", "fade_frames"), &SynthOfflineMixer::schedule_master_effects, DEFVAL(0));
	ClassDB::bind_method(D_METHOD("schedule_tempo", "bpm", "frame", "beat"), &SynthOfflineMixer::schedule_tempo);
	ClassDB::bind_method(D_METHOD("render", "frames"), &SynthOfflineMixer::render);
	ClassDB::bind_method(D_METHOD("render_stems", "frames"), &SynthOfflineMixer::render_stems);
	ClassDB::bind_method(D_METHOD("get_echo_gap"), &SynthOfflineMixer::get_echo_gap);
	ClassDB::bind_method(D_METHOD("get_mixed_frames"), &SynthOfflineMixer::get_mixed_frames);
	ClassDB::bind_method(D_METHOD("get_track_count"), &SynthOfflineMixer::get_track_count);
	ClassDB::bind_method(D_METHOD("get_late_event_count"), &SynthOfflineMixer::get_late_event_count);
	ClassDB::bind_method(D_METHOD("get_stolen_note_count"), &SynthOfflineMixer::get_stolen_note_count);
	ClassDB::bind_method(D_METHOD("get_clipped_sample_count"), &SynthOfflineMixer::get_clipped_sample_count);
	ClassDB::bind_method(D_METHOD("get_non_finite_sample_count"), &SynthOfflineMixer::get_non_finite_sample_count);
}

bool SynthOfflineMixer::init(int p_sample_rate) {
	ERR_FAIL_COND_V_MSG(p_sample_rate < 8000 || p_sample_rate > 192000, false, "SynthOfflineMixer: sample_rate must be between 8000 and 192000.");

	tracks.clear();
	tempo_events.clear();
	mixed_frames = 0;
	sample_rate = p_sample_rate;
	return true;
}

int SynthOfflineMixer::add_track(const Ref<SynthConfiguration> &p_config, int p_polyphony, int p_steal_policy) {
	ERR_FAIL_COND_V_MSG(sample_rate <= 0, -1, "SynthOfflineMixer: init() must be called before add_track().");
	ERR_FAIL_COND_V_MSG(p_config.is_null(), -1, "SynthOfflineMixer: config is null.");
	ERR_FAIL_COND_V_MSG(mixed_frames != 0, -1, "SynthOfflineMixer: tracks cannot be added after rendering has started.");
	ERR_FAIL_INDEX_V_MSG(p_steal_policy, 3, -1, "SynthOfflineMixer: unknown steal_policy.");

	const int polyphony = Math::clamp(p_polyphony, 1, 32);

	Track track;
	track.uses_tuning = p_config->uses_tuning();
	track.playback.instantiate();
	track.playback->set_sample_rate((float)sample_rate);
	track.playback->set_output_stage(p_config->get_soft_clip(), p_config->get_headroom_db());
	track.pool.instantiate();
	track.pool->set_steal_policy(p_steal_policy);
	track.pool->set_voice_settings(p_config->get_voice_mode(), p_config->get_glide_time(), p_config->get_glide_mode());
	track.macros = std::make_shared<SynthMacroBlock>();
	track.macros->declare(p_config);
	track.playback->set_macro_block(track.macros);
	const std::shared_ptr<SynthLevelTap> levels = std::make_shared<SynthLevelTap>();
	track.playback->set_level_tap(levels);

	for (int i = 0; i < polyphony; i++) {
		Ref<AudioStreamGeneratorEngine> engine = EngineFactory::create_engine_from_config(p_config);
		if (engine.is_null()) {
			ERR_FAIL_V_MSG(-1, "SynthOfflineMixer: the configuration produced no engine.");
		}
		engine->set_sample_rate((float)sample_rate);
		synth_bind_macros(engine, track.macros);
		synth_bind_levels(engine, levels);

		Ref<SynthVoice> voice;
		voice.instantiate();
		voice->set_engine(engine);
		track.pool->add_voice(voice);
	}

	track.playback->set_master_effect_chain(p_config->get_master_effect_chain());
	track.queue = tempo_events;
	tracks.push_back(track);
	return (int)tracks.size() - 1;
}

bool SynthOfflineMixer::set_track_tuning(int p_track, const Ref<SynthTuning> &p_tuning) {
	ERR_FAIL_INDEX_V_MSG(p_track, (int)tracks.size(), false, "SynthOfflineMixer: invalid track index.");
	tracks[p_track].tuning = p_tuning;
	return true;
}

bool SynthOfflineMixer::schedule_note(int p_track, float p_note, float p_velocity, int64_t p_on_frame, int64_t p_off_frame, const Dictionary &p_controls) {
	ERR_FAIL_INDEX_V_MSG(p_track, (int)tracks.size(), false, "SynthOfflineMixer: invalid track index.");
	ERR_FAIL_COND_V_MSG(p_on_frame < 0, false, "SynthOfflineMixer: on_frame must be >= 0.");
	ERR_FAIL_COND_V_MSG(p_off_frame >= 0 && p_off_frame < p_on_frame, false, "SynthOfflineMixer: off_frame is before on_frame.");
	if (OutputStage::reject_non_finite(p_note, "note") || OutputStage::reject_non_finite(p_velocity, "velocity")) {
		return false;
	}

	Track &track = tracks[p_track];

	Ref<SynthNoteContext> context;
	context.instantiate();
	context->set_voice_id(track.next_voice_id++);
	context->set_mixer_track(get_instance_id(), p_track);
	context->set_starts_asked(1);

	// The same events AudioSynthPlayer::schedule_note queues.
	SynthNoteEvent event;
	event.type = SynthNoteEvent::START_NOTE;
	event.frame = p_on_frame;
	event.pool = track.pool;
	event.context = context;
	track.queue.push_back(event);

	Array keys = p_controls.keys();
	for (int i = 0; i < keys.size(); i++) {
		const Variant key = keys[i];
		if (key.get_type() != Variant::STRING && key.get_type() != Variant::STRING_NAME) {
			UtilityFunctions::push_warning("SynthOfflineMixer: control names must be strings.");
			continue;
		}
		const Variant value = p_controls[key];
		const Variant::Type type = value.get_type();
		if (type != Variant::INT && type != Variant::FLOAT) {
			UtilityFunctions::push_warning("SynthOfflineMixer: control values must be int or float.");
			continue;
		}

		const String name = key;
		if (OutputStage::reject_non_finite((float)value, name)) {
			continue;
		}
		String macro_name;
		if (synth_parse_macro_name(name, macro_name)) {
			const int slot = find_macro(track, macro_name);
			if (slot >= 0) {
				SynthNoteEvent macro_event;
				macro_event.type = SynthNoteEvent::SET_MACRO;
				macro_event.frame = p_on_frame;
				macro_event.macro = (uint8_t)slot;
				macro_event.value = (float)value;
				track.queue.push_back(macro_event);
			}
			continue;
		}
		String effect_name;
		if (AudioStreamGeneratorEngine::parse_master_name(name, effect_name)) {
			SynthNoteEvent master_event;
			master_event.type = SynthNoteEvent::SET_PARAMETER;
			master_event.frame = p_on_frame;
			master_event.targets = track.playback->master_parameter_set(effect_name, p_on_frame);
			master_event.value = (float)value;
			if (master_event.targets) {
				track.queue.push_back(master_event);
			} else {
				UtilityFunctions::push_warning("SynthOfflineMixer: unknown control '" + name + "'");
			}
			continue;
		}
		const int slot = track.pool->resolve_control(name);
		if (slot < 0) {
			UtilityFunctions::push_warning("SynthOfflineMixer: unknown control '" + name + "': " + track.pool->describe_unknown(name));
			continue;
		}

		SynthNoteEvent parameter_event;
		parameter_event.type = SynthNoteEvent::SET_NOTE_PARAMETER;
		parameter_event.frame = p_on_frame;
		parameter_event.pool = track.pool;
		parameter_event.context = context;
		parameter_event.slot = slot;
		parameter_event.value = (float)value;
		track.queue.push_back(parameter_event);
	}

	SynthNoteEvent note_on;
	note_on.type = SynthNoteEvent::NOTE_ON;
	note_on.frame = p_on_frame;
	note_on.context = context;
	note_on.note = track.tuning.is_valid() && track.uses_tuning ? track.tuning->apply(p_note) : p_note;
	note_on.velocity = p_velocity;
	note_on.note_start = 1;
	track.queue.push_back(note_on);

	if (p_off_frame >= 0) {
		SynthNoteEvent note_off;
		note_off.type = SynthNoteEvent::NOTE_OFF;
		note_off.frame = p_off_frame;
		note_off.context = context;
		track.queue.push_back(note_off);
	}

	last_note = context;
	return true;
}

bool SynthOfflineMixer::queue_note_expression(int p_track, const Ref<SynthNoteContext> &p_context, int p_lane, float p_value, int64_t p_frame, int64_t p_ramp_frames) {
	ERR_FAIL_INDEX_V_MSG(p_track, (int)tracks.size(), false, "SynthOfflineMixer: invalid track index.");
	ERR_FAIL_COND_V_MSG(p_frame < 0, false, "SynthOfflineMixer: frame must be >= 0.");
	ERR_FAIL_COND_V_MSG(p_context.is_null() || !p_context->is_of_mixer_track(get_instance_id(), p_track), false, "SynthOfflineMixer: needs a note of this track (get_last_note()).");
	if (OutputStage::reject_non_finite(p_value, "value")) {
		return false;
	}
	SynthNoteEvent event;
	event.type = SynthNoteEvent::NOTE_EXPRESSION;
	event.context = p_context;
	event.lane = (uint8_t)p_lane;
	event.note_start = p_context->get_starts_asked();
	event.value = p_value;
	event.frame = p_frame;
	event.ramp_frames = (int32_t)CLAMP(p_ramp_frames, (int64_t)0, (int64_t)INT32_MAX);
	tracks[p_track].queue.push_back(event);
	return true;
}

bool SynthOfflineMixer::schedule_note_expression(int p_track, const Ref<SynthNoteContext> &p_context, int p_slot, float p_value, int64_t p_frame, int64_t p_ramp_frames) {
	ERR_FAIL_INDEX_V_MSG(p_slot, SynthNoteContext::EXPRESSION_SLOTS, false, "SynthOfflineMixer: expression slots are 0 to 3.");
	return queue_note_expression(p_track, p_context, p_slot, p_value, p_frame, p_ramp_frames);
}

bool SynthOfflineMixer::schedule_note_bend(int p_track, const Ref<SynthNoteContext> &p_context, float p_semitones, int64_t p_frame, int64_t p_ramp_frames) {
	return queue_note_expression(p_track, p_context, SynthNoteContext::BEND_LANE, p_semitones, p_frame, p_ramp_frames);
}

bool SynthOfflineMixer::queue_parameter(int p_type, int p_track, const String &p_name, float p_value, int64_t p_frame, int64_t p_ramp_frames) {
	ERR_FAIL_INDEX_V_MSG(p_track, (int)tracks.size(), false, "SynthOfflineMixer: invalid track index.");
	ERR_FAIL_COND_V_MSG(p_frame < 0, false, "SynthOfflineMixer: frame must be >= 0.");
	if (OutputStage::reject_non_finite(p_value, p_name)) {
		return false;
	}

	Track &track = tracks[p_track];
	SynthNoteEvent event;
	event.type = (SynthNoteEvent::Type)p_type;
	event.frame = p_frame;
	String macro_name;
	if (synth_parse_macro_name(p_name, macro_name)) {
		const int slot = find_macro(track, macro_name);
		if (slot < 0) {
			return false;
		}
		event.type = SynthNoteEvent::SET_MACRO;
		event.macro = (uint8_t)slot;
		event.value = p_value;
		event.ramp_frames = (int32_t)CLAMP(p_ramp_frames, (int64_t)0, (int64_t)INT32_MAX);
		track.queue.push_back(event);
		return true;
	}
	String effect_name;
	event.targets = AudioStreamGeneratorEngine::parse_master_name(p_name, effect_name)
			? track.playback->master_parameter_set(effect_name, p_frame)
			: track.pool->parameter_set(p_name);
	if (!event.targets) {
		UtilityFunctions::push_warning("SynthOfflineMixer: unknown parameter '" + p_name + "': " + track.pool->describe_unknown(p_name));
		return false;
	}
	event.value = p_value;
	event.ramp_frames = (int32_t)CLAMP(p_ramp_frames, (int64_t)0, (int64_t)INT32_MAX);
	track.queue.push_back(event);
	return true;
}

int SynthOfflineMixer::find_macro(const Track &p_track, const String &p_name) {
	if (p_track.macros->get_names().has(p_name)) {
		return p_track.macros->find(p_name);
	}
	UtilityFunctions::push_warning("SynthOfflineMixer: unknown macro '" + p_name + "'");
	return -1;
}

bool SynthOfflineMixer::schedule_macro(int p_track, const String &p_name, float p_value, int64_t p_frame) {
	ERR_FAIL_INDEX_V_MSG(p_track, (int)tracks.size(), false, "SynthOfflineMixer: invalid track index.");
	return queue_parameter(SynthNoteEvent::SET_PARAMETER, p_track, "macro." + p_name, p_value, p_frame, 0);
}

bool SynthOfflineMixer::schedule_parameter(int p_track, const String &p_name, float p_value, int64_t p_frame) {
	return queue_parameter(SynthNoteEvent::SET_PARAMETER, p_track, p_name, p_value, p_frame, 0);
}

bool SynthOfflineMixer::schedule_parameter_ramp(int p_track, const String &p_name, float p_value, int64_t p_frame, int64_t p_ramp_frames) {
	return queue_parameter(SynthNoteEvent::RAMP_PARAMETER, p_track, p_name, p_value, p_frame, p_ramp_frames);
}

bool SynthOfflineMixer::schedule_master_effects(int p_track, const Ref<EffectChain> &p_chain, int64_t p_frame, int64_t p_fade_frames) {
	ERR_FAIL_INDEX_V_MSG(p_track, (int)tracks.size(), false, "SynthOfflineMixer: invalid track index.");
	ERR_FAIL_COND_V_MSG(p_frame < 0, false, "SynthOfflineMixer: frame must be >= 0.");
	Track &track = tracks[p_track];
	track.queue.push_back(track.playback->master_chain_event(p_chain, p_frame, p_fade_frames));
	return true;
}

bool SynthOfflineMixer::schedule_tempo(double p_bpm, int64_t p_frame, double p_beat) {
	ERR_FAIL_COND_V_MSG(sample_rate <= 0, false, "SynthOfflineMixer: init() must be called before schedule_tempo().");
	if (!SynthTempo::is_valid(p_bpm) || !Math::is_finite(p_beat)) {
		UtilityFunctions::push_warning("SynthOfflineMixer: schedule_tempo needs a tempo of 1 to 1000 BPM and a finite beat.");
		return false;
	}
	SynthNoteEvent event = SynthAudioStreamPlayback::tempo_event(p_bpm, p_frame, p_beat);
	if (event.frame >= 0 && event.frame < mixed_frames) {
		event.frame = -1;
	}
	tempo_events.push_back(event);
	for (Track &track : tracks) {
		track.queue.push_back(event);
	}
	return true;
}

bool SynthOfflineMixer::schedule_gain_ramp(int p_track, float p_gain, int64_t p_frame, int p_ramp_frames, int p_stage) {
	ERR_FAIL_INDEX_V_MSG(p_track, (int)tracks.size(), false, "SynthOfflineMixer: invalid track index.");
	ERR_FAIL_COND_V_MSG(p_frame < 0, false, "SynthOfflineMixer: frame must be >= 0.");
	ERR_FAIL_INDEX_V_MSG(p_stage, SynthAudioStreamPlayback::GAIN_STAGES, false, "SynthOfflineMixer: invalid gain stage.");

	if (OutputStage::reject_non_finite(p_gain, "gain")) {
		return false;
	}

	SynthNoteEvent event;
	event.type = SynthNoteEvent::GAIN_RAMP;
	event.frame = p_frame;
	event.value = p_gain;
	event.ramp_frames = MAX(0, p_ramp_frames);
	event.gain_stage = (uint8_t)p_stage;
	tracks[p_track].queue.push_back(event);
	return true;
}

bool SynthOfflineMixer::schedule_pitch_scale_ramp(int p_track, float p_scale, int64_t p_frame, int p_ramp_frames) {
	ERR_FAIL_INDEX_V_MSG(p_track, (int)tracks.size(), false, "SynthOfflineMixer: invalid track index.");
	ERR_FAIL_COND_V_MSG(p_frame < 0, false, "SynthOfflineMixer: frame must be >= 0.");
	if (OutputStage::reject_non_finite(p_scale, "scale")) {
		return false;
	}
	SynthNoteEvent event;
	event.type = SynthNoteEvent::PITCH_RAMP;
	event.frame = p_frame;
	event.value = p_scale;
	event.ramp_frames = MAX(0, p_ramp_frames);
	tracks[p_track].queue.push_back(event);
	return true;
}

bool SynthOfflineMixer::schedule_silence(int p_track, int64_t p_frame) {
	ERR_FAIL_INDEX_V_MSG(p_track, (int)tracks.size(), false, "SynthOfflineMixer: invalid track index.");
	ERR_FAIL_COND_V_MSG(p_frame < 0, false, "SynthOfflineMixer: frame must be >= 0.");
	Track &track = tracks[p_track];
	// Notes queued before this for after p_frame have not reached the playback, which
	// would take them for later ones: dropped here.
	for (size_t i = track.queue_head; i < track.queue.size(); i++) {
		SynthNoteEvent &event = track.queue[i];
		const bool starts = event.type == SynthNoteEvent::START_NOTE || event.type == SynthNoteEvent::START_VOICE;
		if (event.frame > p_frame && (starts || event.type == SynthNoteEvent::NOTE_ON || event.type == SynthNoteEvent::NOTE_OFF || event.type == SynthNoteEvent::SET_NOTE_PARAMETER || event.type == SynthNoteEvent::NOTE_EXPRESSION)) {
			if (starts && event.context.is_valid()) {
				event.context->drop();
			}
			event.type = SynthNoteEvent::DROPPED;
		}
	}
	SynthNoteEvent event;
	event.type = SynthNoteEvent::SILENCE;
	event.frame = p_frame;
	track.queue.push_back(event);
	return true;
}

void SynthOfflineMixer::push_due_events(Track &r_track, int64_t p_until_frame) {
	while (r_track.queue_head < r_track.queue.size() && r_track.queue[r_track.queue_head].frame < p_until_frame) {
		if (!r_track.playback->push_events(&r_track.queue[r_track.queue_head], 1, false)) {
			// The ring holds fewer events than the playback can have waiting.
			r_track.playback->take_queued_events();
			// Retried on the next slice, so a refusal here is not a lost event.
			if (!r_track.playback->push_events(&r_track.queue[r_track.queue_head], 1, false)) {
				break;
			}
		}
		r_track.queue_head++;
	}
}

bool SynthOfflineMixer::can_render(int p_frames) const {
	ERR_FAIL_COND_V_MSG(sample_rate <= 0, false, "SynthOfflineMixer: init() must be called before render().");
	ERR_FAIL_COND_V_MSG(p_frames < 0 || p_frames > (1 << 26), false, "SynthOfflineMixer: invalid frame count.");
	ERR_FAIL_COND_V_MSG(tracks.empty(), false, "SynthOfflineMixer: no tracks to render.");
	return true;
}

void SynthOfflineMixer::mix(int p_frames, Vector2 *const *p_outputs, size_t p_output_count) {
	for (Track &track : tracks) {
		if (track.queue_head > 0) {
			track.queue.erase(track.queue.begin(), track.queue.begin() + track.queue_head);
			track.queue_head = 0;
		}
		// Stable, so events at the same frame keep their push order
		// (START_VOICE before NOTE_ON before NOTE_OFF).
		std::stable_sort(track.queue.begin(), track.queue.end(), [](const SynthNoteEvent &a, const SynthNoteEvent &b) {
			return a.frame < b.frame;
		});
	}

	int done = 0;
	while (done < p_frames) {
		const int64_t position = mixed_frames + done;
		const int slice = MIN(SynthAudioStreamPlayback::MIX_CHUNK - (int)(position % SynthAudioStreamPlayback::MIX_CHUNK), p_frames - done);
		const int64_t slice_end = position + slice;

		for (size_t t = 0; t < tracks.size(); t++) {
			Track &track = tracks[t];
			Vector2 *dst = p_outputs[p_output_count == 1 ? 0 : t];
			push_due_events(track, slice_end);
			PackedVector2Array part = track.playback->render_offline(slice);
			const int count = MIN(slice, (int)part.size());
			for (int i = 0; i < count; i++) {
				dst[done + i] += part[i];
			}
		}
		done += slice;
	}

	mixed_frames += p_frames;
}

PackedVector2Array SynthOfflineMixer::render(int p_frames) {
	PackedVector2Array output;
	if (!can_render(p_frames) || p_frames == 0) {
		return output;
	}
	output.resize(p_frames);
	output.fill(Vector2());
	Vector2 *dst = output.ptrw();
	mix(p_frames, &dst, 1);
	return output;
}

TypedArray<PackedVector2Array> SynthOfflineMixer::render_stems(int p_frames) {
	TypedArray<PackedVector2Array> stems;
	if (!can_render(p_frames)) {
		return stems;
	}
	// 8 bytes per frame and track.
	ERR_FAIL_COND_V_MSG((int64_t)p_frames * (int64_t)tracks.size() > (1 << 26), stems,
			"SynthOfflineMixer: render_stems() of more than 2^26 frames over all tracks; render in smaller pieces.");

	std::vector<PackedVector2Array> outputs(tracks.size());
	std::vector<Vector2 *> pointers(tracks.size(), nullptr);
	for (size_t t = 0; t < tracks.size(); t++) {
		outputs[t].resize(p_frames);
		outputs[t].fill(Vector2());
		pointers[t] = outputs[t].ptrw();
	}
	if (p_frames > 0) {
		mix(p_frames, pointers.data(), pointers.size());
	}
	for (const PackedVector2Array &output : outputs) {
		stems.push_back(output);
	}
	return stems;
}

double SynthOfflineMixer::get_echo_gap() const {
	float longest = 0.0f;
	for (const Track &track : tracks) {
		float voices = 0.0f;
		for (int i = 0; i < track.pool->get_voice_count(); i++) {
			const Ref<AudioStreamGeneratorEngine> engine = track.pool->get_voice(i)->get_engine();
			bool muting = false;
			float gap = engine->get_echo_sum(muting);
			if (muting) {
				gap = MAX(gap, engine->get_tail_length());
			}
			voices = MAX(voices, gap);
		}
		longest = MAX(longest, voices + track.playback->get_master_echo_gap());
	}
	return longest;
}

int64_t SynthOfflineMixer::get_mixed_frames() const {
	return mixed_frames;
}

int SynthOfflineMixer::get_track_count() const {
	return (int)tracks.size();
}

int64_t SynthOfflineMixer::get_late_event_count() const {
	int64_t late = 0;
	for (const Track &track : tracks) {
		if (track.playback.is_valid()) {
			late += track.playback->get_late_event_count();
		}
	}
	return late;
}

int64_t SynthOfflineMixer::get_stolen_note_count() const {
	int64_t count = 0;
	for (const Track &track : tracks) {
		count += track.playback->get_stolen_note_count();
	}
	return count;
}

int64_t SynthOfflineMixer::get_ramp_overflow_count() const {
	int64_t count = 0;
	for (const Track &track : tracks) {
		count += track.playback->get_ramp_overflow_count();
	}
	return count;
}

int64_t SynthOfflineMixer::get_clipped_sample_count() const {
	int64_t count = 0;
	for (const Track &track : tracks) {
		if (track.playback.is_valid()) {
			count += track.playback->get_clipped_sample_count();
		}
	}
	return count;
}

int64_t SynthOfflineMixer::get_non_finite_sample_count() const {
	int64_t count = 0;
	for (const Track &track : tracks) {
		if (track.playback.is_valid()) {
			count += track.playback->get_non_finite_sample_count();
		}
	}
	return count;
}

} // namespace godot
