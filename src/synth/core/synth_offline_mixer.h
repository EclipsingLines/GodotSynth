#ifndef SYNTH_OFFLINE_MIXER_H
#define SYNTH_OFFLINE_MIXER_H

#include "modulated_parameter.h"
#include "synth_audio_stream_playback.h"
#include "synth_configuration.h"
#include "synth_voice.h"
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <cstdint>
#include <utility>
#include <vector>

namespace godot {

/**
 * @brief Mixes several frame-scheduled tracks without the audio server.
 *
 * Each track owns a SynthAudioStreamPlayback and a fixed voice pool, so the
 * output goes through the same mix path (voices, per-voice effects and master
 * effect chain) as AudioSynthPlayer. Notes are scheduled by absolute frame;
 * the whole schedule is known up front, so a voice is picked from the notes'
 * frames instead of round robin. Both paths steal a voice when the pool is full, one whose note is over first.
 *
 * Two mixers given the same calls produce bit-identical output. Splitting one
 * long render() into several calls is not guaranteed bit-identical, because the
 * engine's modulation update phase restarts per chunk. Frames are samples at
 * init()'s sample rate. Controls persist on the voice like in AudioSynthPlayer.
 */
class SynthOfflineMixer : public RefCounted {
	GDCLASS(SynthOfflineMixer, RefCounted)

private:
	struct Track {
		Ref<SynthConfiguration> config;
		Ref<SynthAudioStreamPlayback> playback;
		std::vector<Ref<SynthVoice>> voices;
		std::vector<int64_t> busy_until; // per voice: frame the last scheduled note is released at (INT64_MAX = held)
		// Per voice, for NoteEnding's rules, which depend on the amplitude's base
		// value: the voice's amplitude parameter and the values scheduled for it,
		// as (frame, value). Controls stay on the voice.
		std::vector<Ref<ModulatedParameter>> amplitudes;
		std::vector<std::vector<std::pair<int64_t, float>>> levels;
		// A sustain-0 note: its envelope is at rest from this frame, before any
		// note-off (off_frame, -1 = none). -1 for every other note.
		std::vector<int64_t> rest_frame;
		std::vector<int64_t> off_frame;
		std::vector<int64_t> ends_at; // When the last scheduled note is over and the voice only rings out
		std::vector<int64_t> taken; // Order in which the voices were last taken (0 = never)
		// A copy of the amplitude parameter to evaluate base values with.
		Ref<ModulatedParameter> probe;
		float configured_level = 0.0f;
		// Frames after which the envelope of a held note rests at zero (sustain 0); -1 = never.
		int64_t held_frames = -1;
		int64_t release_frames = 0;
		std::vector<SynthNoteEvent> queue; // events not yet handed to the playback
		size_t queue_head = 0; // queue[0..queue_head) were already pushed
	};

	int sample_rate = 0;
	int64_t mixed_frames = 0;
	int64_t next_voice_id = 1;
	std::vector<Track> tracks;

	void push_due_events(Track &r_track, int64_t p_until_frame);
	// Whether an envelope at rest at p_frame leaves the voice silent.
	static bool is_silent_at_rest(Track &r_track, int p_voice, int64_t p_frame);
	// Works out when a sustain-0 note's voice is free, from the amplitude
	// scheduled up to where its envelope comes to rest.
	static void apply_rest(Track &r_track, int p_voice);

protected:
	static void _bind_methods();

public:
	bool init(int p_sample_rate);
	int add_track(const Ref<SynthConfiguration> &p_config, int p_polyphony = 16);
	bool schedule_note(int p_track, float p_note, float p_velocity, int64_t p_on_frame, int64_t p_off_frame, const Dictionary &p_controls = Dictionary());
	bool schedule_parameter(int p_track, const String &p_name, float p_value, int64_t p_frame);
	bool schedule_gain_ramp(int p_track, float p_gain, int64_t p_frame, int p_ramp_frames);
	PackedVector2Array render(int p_frames);
	int64_t get_mixed_frames() const;
	int get_track_count() const;
	int64_t get_late_event_count() const; // sum over the tracks' playbacks
	int64_t get_clipped_sample_count() const; // per track, before the tracks are summed
	// A bad voice sample counts once, a bad master sample once per channel
	// (see AudioSynthPlayer).
	int64_t get_non_finite_sample_count() const; // sum over the tracks' playbacks
};

} // namespace godot

#endif // SYNTH_OFFLINE_MIXER_H
