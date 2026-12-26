#ifndef SYNTH_OFFLINE_MIXER_H
#define SYNTH_OFFLINE_MIXER_H

#include "modulated_parameter.h"
#include "synth_audio_stream_playback.h"
#include "synth_configuration.h"
#include "synth_tuning.h"
#include "synth_voice.h"
#include <cstdint>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/typed_array.hpp>
#include <vector>

namespace godot {

/**
 * @brief Mixes several frame-scheduled tracks without the audio server.
 *
 * Each track owns a SynthAudioStreamPlayback and a SynthVoicePool and queues the
 * same events AudioSynthPlayer does, so the output goes through the same mix path
 * and the same choice of voices: a schedule plays alike live and offline.
 *
 * Two mixers given the same calls produce bit-identical output, however render()
 * is cut into calls: what the mix decides once per block, it decides on every
 * SynthNoteContext::STREAM_STEP-th frame. Events that change nothing do not
 * change it either. tests/test_block_size.gd holds this and lists what does
 * differ. Frames are samples at init()'s sample rate. Controls persist on the
 * voice like in AudioSynthPlayer.
 */
class SynthOfflineMixer : public RefCounted {
	GDCLASS(SynthOfflineMixer, RefCounted)

private:
	struct Track {
		Ref<SynthAudioStreamPlayback> playback;
		Ref<SynthVoicePool> pool;
		std::vector<SynthNoteEvent> queue; // events not yet handed to the playback
		std::shared_ptr<SynthMacroBlock> macros;
		Ref<SynthTuning> tuning; // Null: equal temperament
		bool uses_tuning = true; // False for a drum sound
		int64_t next_voice_id = 1; // Per track, as every player counts its own
		size_t queue_head = 0; // queue[0..queue_head) were already pushed
	};

	int sample_rate = 0;
	int64_t mixed_frames = 0;
	std::vector<Track> tracks;
	std::vector<SynthNoteEvent> tempo_events; // For the tracks added later

	// The slot of a macro the track's configuration has, or -1 with a warning.
	static int find_macro(const Track &p_track, const String &p_name);
	void push_due_events(Track &r_track, int64_t p_until_frame);
	// Mixes p_frames. Each track is added into p_outputs[track], or all into p_outputs[0] when
	// there is only one output, in track order.
	void mix(int p_frames, Vector2 *const *p_outputs, size_t p_output_count);
	bool can_render(int p_frames) const;
	Ref<SynthNoteContext> last_note; // Of schedule_note()
	bool queue_note_expression(int p_track, const Ref<SynthNoteContext> &p_context, int p_lane, float p_value, int64_t p_frame, int64_t p_ramp_frames);
	// Queues one SET_PARAMETER or RAMP_PARAMETER; false for bad arguments.
	bool queue_parameter(int p_type, int p_track, const String &p_name, float p_value, int64_t p_frame, int64_t p_ramp_frames);

protected:
	static void _bind_methods();

public:
	bool init(int p_sample_rate);
	int add_track(const Ref<SynthConfiguration> &p_config, int p_polyphony = 16, int p_steal_policy = SynthVoicePool::STEAL_QUIETEST);
	// The track's tuning for the notes scheduled from now on, as AudioSynthPlayer.tuning.
	bool set_track_tuning(int p_track, const Ref<SynthTuning> &p_tuning);
	bool schedule_note(int p_track, float p_note, float p_velocity, int64_t p_on_frame, int64_t p_off_frame, const Dictionary &p_controls = Dictionary());
	// The note the last successful schedule_note() made, to bend or express.
	Ref<SynthNoteContext> get_last_note() const { return last_note; }
	// As AudioSynthPlayer's, for a note of p_track.
	bool schedule_note_expression(int p_track, const Ref<SynthNoteContext> &p_context, int p_slot, float p_value, int64_t p_frame, int64_t p_ramp_frames = 0);
	bool schedule_note_bend(int p_track, const Ref<SynthNoteContext> &p_context, float p_semitones, int64_t p_frame, int64_t p_ramp_frames = 0);
	bool schedule_parameter(int p_track, const String &p_name, float p_value, int64_t p_frame);
	bool schedule_parameter_ramp(int p_track, const String &p_name, float p_value, int64_t p_frame, int64_t p_ramp_frames);
	// As AudioSynthPlayer::schedule_macro.
	bool schedule_macro(int p_track, const String &p_name, float p_value, int64_t p_frame);
	bool schedule_gain_ramp(int p_track, float p_gain, int64_t p_frame, int p_ramp_frames, int p_stage = 0);
	// As AudioSynthPlayer::schedule_pitch_scale_ramp and schedule_silence.
	bool schedule_pitch_scale_ramp(int p_track, float p_scale, int64_t p_frame, int p_ramp_frames);
	bool schedule_silence(int p_track, int64_t p_frame);
	// As AudioSynthPlayer::schedule_master_effects, for p_track.
	bool schedule_master_effects(int p_track, const Ref<EffectChain> &p_chain, int64_t p_frame, int64_t p_fade_frames = 0);
	// As AudioSynthPlayer::schedule_tempo, for every track.
	bool schedule_tempo(double p_bpm, int64_t p_frame, double p_beat);
	PackedVector2Array render(int p_frames);
	// One array per track, in add_track order: what render() would have summed.
	TypedArray<PackedVector2Array> render_stems(int p_frames);
	int64_t get_mixed_frames() const;
	// The longest silence the effects can leave before an echo, in seconds.
	double get_echo_gap() const;
	int get_track_count() const;
	int64_t get_late_event_count() const; // sum over the tracks' playbacks
	int64_t get_stolen_note_count() const; // sum over the tracks
	int64_t get_ramp_overflow_count() const; // sum over the tracks
	int64_t get_clipped_sample_count() const; // per track, before the tracks are summed
	// A bad voice sample counts once, a bad master sample once per channel
	// (see AudioSynthPlayer).
	int64_t get_non_finite_sample_count() const; // sum over the tracks' playbacks
};

} // namespace godot

#endif // SYNTH_OFFLINE_MIXER_H
