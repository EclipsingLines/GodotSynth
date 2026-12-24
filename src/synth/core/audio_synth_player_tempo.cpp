// The tempo of an AudioSynthPlayer (see SynthTempo).

#include "audio_synth_player.h"
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {

void AudioSynthPlayer::_bind_tempo_methods() {
	ClassDB::bind_method(D_METHOD("set_tempo", "bpm"), &AudioSynthPlayer::set_tempo);
	ClassDB::bind_method(D_METHOD("get_tempo"), &AudioSynthPlayer::get_tempo);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "tempo", PROPERTY_HINT_RANGE, "1,1000,0.01,suffix:BPM"), "set_tempo", "get_tempo");
	ClassDB::bind_method(D_METHOD("schedule_tempo", "bpm", "frame", "beat"), &AudioSynthPlayer::schedule_tempo);
}

bool AudioSynthPlayer::send_tempo(double p_bpm, int64_t p_frame, double p_beat) {
	// Without a playback the next one gets it (acquire_playback()).
	if (playback.is_null() || playback->is_abandoned()) {
		return true;
	}
	if (!playback->queue_tempo(p_bpm, p_frame, p_beat)) {
		UtilityFunctions::push_warning("AudioSynthPlayer: note event queue is full, tempo change dropped.");
		return false;
	}
	return true;
}

void AudioSynthPlayer::set_tempo(double p_bpm) {
	if (!SynthTempo::is_valid(p_bpm)) {
		UtilityFunctions::push_warning("AudioSynthPlayer: tempo must be between 1 and 1000 BPM, got " + String::num(p_bpm));
		return;
	}
	tempo = p_bpm;
	follow_play();
	send_tempo(p_bpm, -1, NAN);
}

bool AudioSynthPlayer::schedule_tempo(double p_bpm, int64_t p_frame, double p_beat) {
	if (!SynthTempo::is_valid(p_bpm) || !Math::is_finite(p_beat)) {
		UtilityFunctions::push_warning("AudioSynthPlayer: schedule_tempo needs a tempo of 1 to 1000 BPM and a finite beat.");
		return false;
	}
	if (!ensure_playback()) {
		UtilityFunctions::push_warning("AudioSynthPlayer: cannot schedule a tempo without a playback.");
		return false;
	}
	if (!send_tempo(p_bpm, p_frame, p_beat)) {
		return false;
	}
	tempo = p_bpm;
	return true;
}

} // namespace godot
