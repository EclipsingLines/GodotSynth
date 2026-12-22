#include "synth_offline_mixer.h"
#include "audio_stream_generator_engine.h"
#include "engine_factory.h"
#include "modulated_parameter.h"
#include "note_ending.h"
#include "output_stage_report.h"
#include "synth_configuration.h"
#include "synth_voice.h"
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>
#include <godot_cpp/variant/utility_functions.hpp>
#include <algorithm>

namespace godot {

void SynthOfflineMixer::_bind_methods() {
	ClassDB::bind_method(D_METHOD("init", "sample_rate"), &SynthOfflineMixer::init);
	ClassDB::bind_method(D_METHOD("add_track", "config", "polyphony"), &SynthOfflineMixer::add_track, DEFVAL(16));
	ClassDB::bind_method(D_METHOD("schedule_note", "track", "note", "velocity", "on_frame", "off_frame", "controls"), &SynthOfflineMixer::schedule_note, DEFVAL(Dictionary()));
	ClassDB::bind_method(D_METHOD("schedule_parameter", "track", "name", "value", "frame"), &SynthOfflineMixer::schedule_parameter);
	ClassDB::bind_method(D_METHOD("schedule_gain_ramp", "track", "gain", "frame", "ramp_frames"), &SynthOfflineMixer::schedule_gain_ramp);
	ClassDB::bind_method(D_METHOD("render", "frames"), &SynthOfflineMixer::render);
	ClassDB::bind_method(D_METHOD("get_mixed_frames"), &SynthOfflineMixer::get_mixed_frames);
	ClassDB::bind_method(D_METHOD("get_track_count"), &SynthOfflineMixer::get_track_count);
	ClassDB::bind_method(D_METHOD("get_late_event_count"), &SynthOfflineMixer::get_late_event_count);
	ClassDB::bind_method(D_METHOD("get_clipped_sample_count"), &SynthOfflineMixer::get_clipped_sample_count);
	ClassDB::bind_method(D_METHOD("get_non_finite_sample_count"), &SynthOfflineMixer::get_non_finite_sample_count);
}

bool SynthOfflineMixer::init(int p_sample_rate) {
	ERR_FAIL_COND_V_MSG(p_sample_rate < 8000 || p_sample_rate > 192000, false, "SynthOfflineMixer: sample_rate must be between 8000 and 192000.");

	tracks.clear();
	mixed_frames = 0;
	next_voice_id = 1;
	sample_rate = p_sample_rate;
	return true;
}

int SynthOfflineMixer::add_track(const Ref<SynthConfiguration> &p_config, int p_polyphony) {
	ERR_FAIL_COND_V_MSG(sample_rate <= 0, -1, "SynthOfflineMixer: init() must be called before add_track().");
	ERR_FAIL_COND_V_MSG(p_config.is_null(), -1, "SynthOfflineMixer: config is null.");
	ERR_FAIL_COND_V_MSG(mixed_frames != 0, -1, "SynthOfflineMixer: tracks cannot be added after rendering has started.");

	const int polyphony = Math::clamp(p_polyphony, 1, 32);

	Track track;
	track.config = p_config;
	track.playback.instantiate();
	track.playback->set_sample_rate((float)sample_rate);
	track.playback->set_output_stage(p_config->get_soft_clip(), p_config->get_headroom_db());

	for (int i = 0; i < polyphony; i++) {
		Ref<AudioStreamGeneratorEngine> engine = EngineFactory::create_engine_from_config(p_config);
		if (engine.is_null()) {
			ERR_FAIL_V_MSG(-1, "SynthOfflineMixer: the configuration produced no engine.");
		}
		engine->set_sample_rate((float)sample_rate);

		Ref<SynthVoice> voice;
		voice.instantiate();
		voice->set_engine(engine);
		track.voices.push_back(voice);
		track.busy_until.push_back(0);
		track.amplitudes.push_back(engine->get_parameter("amplitude"));
		track.levels.emplace_back();
		track.rest_frame.push_back(-1);
		track.off_frame.push_back(-1);
		track.ends_at.push_back(0);
		track.taken.push_back(0);
	}

	// As NoteEnding will find out while rendering: a held note at sustain 0
	// frees its voice.
	const Ref<ModulatedParameter> amplitude = track.amplitudes[0];
	if (amplitude.is_valid() && amplitude->get_mod_source_ptr()) {
		track.probe = amplitude->duplicate();
		track.configured_level = amplitude->get_base_value();
		const float seconds = amplitude->get_mod_source_ptr()->get_time_to_rest_at_zero();
		if (seconds >= 0.0f) {
			track.held_frames = (int64_t)(seconds * (float)sample_rate);
		}
		track.release_frames = (int64_t)(amplitude->get_mod_source_ptr()->get_release_time() * (float)sample_rate);
	}

	track.playback->set_master_effect_chain(p_config->get_master_effect_chain());
	tracks.push_back(track);
	return (int)tracks.size() - 1;
}

bool SynthOfflineMixer::is_silent_at_rest(Track &r_track, int p_voice, int64_t p_frame) {
	float level = r_track.configured_level;
	int64_t since = -1;
	for (const std::pair<int64_t, float> &change : r_track.levels[p_voice]) {
		if (change.first <= p_frame && change.first >= since) {
			since = change.first;
			level = change.second;
		}
	}
	r_track.probe->set_base_value(level);
	return Math::abs(r_track.probe->get_value_for(0.0f)) < NoteEnding::SILENT_AMPLITUDE;
}

void SynthOfflineMixer::apply_rest(Track &r_track, int p_voice) {
	const int64_t rest = r_track.rest_frame[p_voice];
	if (rest < 0) {
		return;
	}
	const bool ends = is_silent_at_rest(r_track, p_voice, rest);
	const int64_t off = r_track.off_frame[p_voice];
	if (off >= 0) {
		r_track.busy_until[p_voice] = off;
		r_track.ends_at[p_voice] = ends ? rest : off + r_track.release_frames;
	} else {
		r_track.busy_until[p_voice] = r_track.ends_at[p_voice] = ends ? rest : INT64_MAX;
	}
}

bool SynthOfflineMixer::schedule_note(int p_track, float p_note, float p_velocity, int64_t p_on_frame, int64_t p_off_frame, const Dictionary &p_controls) {
	ERR_FAIL_INDEX_V_MSG(p_track, (int)tracks.size(), false, "SynthOfflineMixer: invalid track index.");
	ERR_FAIL_COND_V_MSG(p_on_frame < 0, false, "SynthOfflineMixer: on_frame must be >= 0.");
	ERR_FAIL_COND_V_MSG(p_off_frame >= 0 && p_off_frame < p_on_frame, false, "SynthOfflineMixer: off_frame is before on_frame.");
	if (OutputStage::reject_non_finite(p_note, "note") || OutputStage::reject_non_finite(p_velocity, "velocity")) {
		return false;
	}

	Track &track = tracks[p_track];

	// Release allowance: a voice is only free once its last note has had time to release.
	const int64_t guard = sample_rate / 2;
	int voice_index = -1;
	for (int i = 0; i < (int)track.voices.size(); i++) {
		if (track.busy_until[i] <= p_on_frame - guard && track.ends_at[i] <= p_on_frame) {
			voice_index = i;
			break;
		}
	}
	if (voice_index < 0) {
		// All voices are busy. As in AudioSynthPlayer, a voice whose note is over
		// goes first, the one that has been over longest.
		for (int i = 0; i < (int)track.voices.size(); i++) {
			if (track.ends_at[i] <= p_on_frame && (voice_index < 0 || std::make_pair(track.ends_at[i], track.taken[i]) < std::make_pair(track.ends_at[voice_index], track.taken[voice_index]))) {
				voice_index = i;
			}
		}
	}
	if (voice_index < 0) {
		// Every voice still sounds: steal the one free earliest, and of held
		// notes and other ties the one taken longest ago, as AudioSynthPlayer does.
		voice_index = 0;
		for (int i = 1; i < (int)track.voices.size(); i++) {
			if (std::make_pair(track.busy_until[i], track.taken[i]) < std::make_pair(track.busy_until[voice_index], track.taken[voice_index])) {
				voice_index = i;
			}
		}
	}

	const Ref<SynthVoice> &voice = track.voices[voice_index];
	Ref<SynthNoteContext> context;
	context.instantiate();
	track.taken[voice_index] = next_voice_id;
	context->set_voice_id(next_voice_id++);

	SynthNoteEvent event;
	event.type = SynthNoteEvent::START_VOICE;
	event.frame = p_on_frame;
	event.voice = voice;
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
		Ref<ModulatedParameter> parameter = voice->get_engine()->resolve_parameter(name);
		if (parameter.is_null()) {
			UtilityFunctions::push_warning("SynthOfflineMixer: unknown control '" + name + "'");
			continue;
		}

		if (parameter == track.amplitudes[voice_index]) {
			track.levels[voice_index].emplace_back(p_on_frame, (float)value);
		}

		SynthNoteEvent parameter_event;
		parameter_event.type = SynthNoteEvent::SET_PARAMETER;
		parameter_event.frame = p_on_frame;
		parameter_event.parameter = parameter;
		parameter_event.value = (float)value;
		track.queue.push_back(parameter_event);
	}

	SynthNoteEvent note_on;
	note_on.type = SynthNoteEvent::NOTE_ON;
	note_on.frame = p_on_frame;
	note_on.context = context;
	note_on.note = p_note;
	note_on.velocity = p_velocity;
	track.queue.push_back(note_on);

	if (p_off_frame >= 0) {
		SynthNoteEvent note_off;
		note_off.type = SynthNoteEvent::NOTE_OFF;
		note_off.frame = p_off_frame;
		note_off.context = context;
		track.queue.push_back(note_off);
	}

	// When the voice is free again, now that the note's controls are in.
	int64_t busy_until = INT64_MAX;
	int64_t ends_at = INT64_MAX;
	if (p_off_frame >= 0) {
		busy_until = p_off_frame;
		ends_at = p_off_frame + track.release_frames;
		if (!(p_velocity > 0.0f)) {
			ends_at = p_off_frame; // Silent, so over at note-off
		}
	} else if (!(p_velocity > 0.0f)) {
		busy_until = ends_at = p_on_frame;
	}
	track.busy_until[voice_index] = busy_until;
	track.ends_at[voice_index] = ends_at;
	// A sustain-0 note also ends once its envelope is at rest, if the amplitude
	// is silent there; schedule_parameter() can still change that.
	int64_t rest = -1;
	if (track.held_frames >= 0 && p_velocity > 0.0f && (p_off_frame < 0 || p_on_frame + track.held_frames < p_off_frame)) {
		rest = p_on_frame + track.held_frames;
	}
	track.rest_frame[voice_index] = rest;
	track.off_frame[voice_index] = p_off_frame;
	apply_rest(track, voice_index);

	return true;
}

bool SynthOfflineMixer::schedule_parameter(int p_track, const String &p_name, float p_value, int64_t p_frame) {
	ERR_FAIL_INDEX_V_MSG(p_track, (int)tracks.size(), false, "SynthOfflineMixer: invalid track index.");
	ERR_FAIL_COND_V_MSG(p_frame < 0, false, "SynthOfflineMixer: frame must be >= 0.");
	if (OutputStage::reject_non_finite(p_value, p_name)) {
		return false;
	}

	Track &track = tracks[p_track];
	bool found = false;
	for (int i = 0; i < (int)track.voices.size(); i++) {
		const Ref<SynthVoice> &voice = track.voices[i];
		if (voice.is_null() || voice->get_engine().is_null()) {
			continue;
		}

		Ref<ModulatedParameter> parameter = voice->get_engine()->resolve_parameter(p_name);
		if (parameter.is_null()) {
			continue;
		}

		SynthNoteEvent event;
		event.type = SynthNoteEvent::SET_PARAMETER;
		event.frame = p_frame;
		event.parameter = parameter;
		event.value = p_value;
		track.queue.push_back(event);
		found = true;

		if (parameter == track.amplitudes[i]) {
			track.levels[i].emplace_back(p_frame, p_value);
			// Whether a sustain-0 note ends by itself depends on the amplitude
			// when its envelope comes to rest.
			if (p_frame <= track.rest_frame[i]) {
				apply_rest(track, i);
			}
		}
	}

	if (!found) {
		UtilityFunctions::push_warning("SynthOfflineMixer: unknown parameter '" + p_name + "'");
	}
	return found;
}

bool SynthOfflineMixer::schedule_gain_ramp(int p_track, float p_gain, int64_t p_frame, int p_ramp_frames) {
	ERR_FAIL_INDEX_V_MSG(p_track, (int)tracks.size(), false, "SynthOfflineMixer: invalid track index.");
	ERR_FAIL_COND_V_MSG(p_frame < 0, false, "SynthOfflineMixer: frame must be >= 0.");

	if (OutputStage::reject_non_finite(p_gain, "gain")) {
		return false;
	}

	SynthNoteEvent event;
	event.type = SynthNoteEvent::GAIN_RAMP;
	event.frame = p_frame;
	event.value = p_gain;
	event.ramp_frames = MAX(0, p_ramp_frames);
	tracks[p_track].queue.push_back(event);
	return true;
}

void SynthOfflineMixer::push_due_events(Track &r_track, int64_t p_until_frame) {
	while (r_track.queue_head < r_track.queue.size() && r_track.queue[r_track.queue_head].frame < p_until_frame) {
		// Retried on the next slice, so a refusal here is not a lost event.
		if (!r_track.playback->push_events(&r_track.queue[r_track.queue_head], 1, false)) {
			break;
		}
		r_track.queue_head++;
	}
}

PackedVector2Array SynthOfflineMixer::render(int p_frames) {
	PackedVector2Array output;
	ERR_FAIL_COND_V_MSG(sample_rate <= 0, output, "SynthOfflineMixer: init() must be called before render().");
	ERR_FAIL_COND_V_MSG(p_frames < 0 || p_frames > (1 << 26), output, "SynthOfflineMixer: invalid frame count.");
	ERR_FAIL_COND_V_MSG(tracks.empty(), output, "SynthOfflineMixer: no tracks to render.");
	if (p_frames == 0) {
		return output;
	}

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

	output.resize(p_frames);
	Vector2 *dst = output.ptrw();
	for (int i = 0; i < p_frames; i++) {
		dst[i] = Vector2();
	}

	int done = 0;
	while (done < p_frames) {
		const int64_t position = mixed_frames + done;
		const int slice = MIN(SynthAudioStreamPlayback::MIX_CHUNK - (int)(position % SynthAudioStreamPlayback::MIX_CHUNK), p_frames - done);
		const int64_t slice_end = position + slice;

		for (Track &track : tracks) {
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
	return output;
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
