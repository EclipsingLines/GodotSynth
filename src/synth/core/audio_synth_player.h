#pragma once
#include "synth_audio_stream.h"
#include "synth_audio_stream_playback.h" // Add this include
#include "synth_macros.h"
#include "synth_note_context.h"
#include "synth_target.h"
#include "synth_tuning.h"
#include "synth_voice_pool.h"
#include <godot_cpp/classes/audio_stream_player.hpp>

namespace godot {

class SynthConfiguration;
class SynthPreset;
class SynthSpeakerStream;

class AudioSynthPlayer : public AudioStreamPlayer {
	GDCLASS(AudioSynthPlayer, AudioStreamPlayer);

public:
	// The values of SynthVoicePool::StealPolicy.
	enum StealPolicy {
		STEAL_QUIETEST = SynthVoicePool::STEAL_QUIETEST,
		STEAL_OLDEST = SynthVoicePool::STEAL_OLDEST,
		STEAL_DROP_NEW = SynthVoicePool::STEAL_DROP_NEW,
	};
	enum MeterBand {
		BAND_LOW,
		BAND_MID,
		BAND_HIGH,
	};

private:
	Ref<SynthConfiguration> configuration;
	Ref<SynthAudioStream> stream;
	Ref<SynthAudioStreamPlayback> playback;
	float sample_rate;
	// The bus this player last took from a configuration. Any other value of
	// `bus` was set by the user and is left alone.
	StringName configured_bus = "Master";
	// The last value written to the `bus` property. get_bus() reads "Master" while the bus
	// does not exist, so this is the only trace of a bus that is set before it is added.
	StringName requested_bus;

	// The macro values: one block for the player's life, so that a value stays
	// across playbacks and configurations.
	std::shared_ptr<SynthMacroBlock> macro_block = std::make_shared<SynthMacroBlock>();
	// The voice mix level SynthLevelModSources read: one per playback, with the
	// pools made for it, as two playbacks cannot share a clock.
	std::shared_ptr<SynthLevelTap> level_tap = std::make_shared<SynthLevelTap>();
	bool warned_level_tap_full = false;
	// A tap with no slot taken, for the voices of the pool and those to come.
	// Only while no playback holds a voice of the pool.
	void renew_level_tap();
	void warn_if_level_tap_full();
	// The synth of the node's newest stream playback, or null.
	const SynthAudioStreamPlayback *stream_synth() const;
	bool meter_enabled = false;
	float meter_release_ms = SynthMeter::DEFAULT_RELEASE_MS;
	void sync_meter();
	// A meter value of the playback that is heard now, else 0.
	float read_meter(int p_value) const;
	// The slot of a macro the configuration has, or -1 after a warning.
	int find_macro(const String &p_name, const char *p_what);

	// See set_tuning(). Shared with the playbacks, for their queue_note().
	std::shared_ptr<SynthTuningSlot> tuning_slot = std::make_shared<SynthTuningSlot>();

	// See set_tempo(). A new playback starts with it.
	double tempo = SynthTempo::DEFAULT_BPM;
	bool send_tempo(double p_bpm, int64_t p_frame, double p_beat);

	// Voice pool management. The audio thread picks the voice of each note.
	int polyphony = 8; // Default polyphony
	StealPolicy steal_policy = STEAL_QUIETEST;
	bool load_shedding = true;
	Ref<SynthVoicePool> voice_pool;
	int64_t next_voice_id = 1; // Unique, monotonically increasing note/voice id
	uint64_t collected_at_msec = 0;

	// How long a stopped stream keeps its playback before _process() releases it,
	// and then until the audio thread has mixed (see has_mixed_since()).
	static constexpr uint64_t STOP_GRACE_MSEC = 100;
	uint64_t stopped_at_msec = 0;
	// A playback that play() replaced, kept while Godot fades it out.
	Ref<SynthAudioStreamPlayback> replaced_playback;
	uint64_t replaced_at_msec = 0;

	// The host (see synth_speaker.h): a node set by path or directly. All of what
	// concerns it is in audio_synth_player_host.cpp.
	NodePath host_path;
	uint64_t host_object = 0;
	uint64_t attached_host = 0; // Instance id of the node attached to
	Ref<SynthSpeakerStream> speaker; // Null when the host has been taken over
	uint64_t speaker_playback = 0; // Instance id of the playback the speaker copies
	uint64_t ordered_play = 0; // The host playback this node was last restarted for
	uint64_t host_played_at_msec = 0;
	bool host_warned = false;
	// The host's pitch_scale and the rate its playback reported when last looked at
	// (see hand_over_host_pitch()).
	float host_pitch_seen = 1.0f;
	float host_rate_seen = 1.0f;
	String editor_warnings; // As last shown (editor only)

	bool has_host_setting() const { return !host_path.is_empty() || host_object != 0; }
	Node *find_host() const;
	// What is wrong with the host setting; empty when nothing is.
	String host_problem() const;
	// Attaches, detaches and keeps the host playing, as the setting asks.
	void update_host();
	void attach_host(Node *p_host);
	void detach_host();
	void retake_host();
	// The playback or the volume changed.
	void sync_host();
	// The host's playback reports the rate scale only after the synth has rendered,
	// so a new pitch_scale of the host is passed on before a note is queued.
	void hand_over_host_pitch();

	// Gives up the current playback: the notes it holds are dropped (their
	// contexts read as finished) and the pool's voices are free again.
	void release_playback();
	// play() on a playing player gives it a new playback: takes that one over.
	void follow_play();
	void abandon_replaced();
	// Whether the audio driver has asked for sound since p_msec (Time ticks), which
	// is a mix step unless its buffer is smaller than one. Godot mixes a
	// stopped playback once more to fade it out: given up before that, it would
	// render silence there, and the sound would step to it.
	static bool has_mixed_since(uint64_t p_msec);

	// Helper methods for voice pool
	// p_read_macros: sources may have been added since the configuration was assigned.
	void initialize_voice_pool(bool p_read_macros = true);
	// Sends the configuration's voice_mode and glide settings to the pool.
	void sync_voice_settings();
	// The pool with voices that can play, built if need be; false without an engine.
	bool ensure_voice_pool();
	bool ensure_playback();
	// Sends the configuration's master effect chain (or none) to the playback.
	// Called whenever the playback or the configuration changes.
	void sync_master_chain();
	// Queues p_chain for the playback, which must be valid.
	bool send_master_chain(const Ref<EffectChain> &p_chain, int64_t p_frame, int64_t p_fade_frames);
	// Set by crossfade_master_effects() and schedule_master_effects(), in place of
	// the configuration's chain until a configuration is assigned.
	Ref<EffectChain> master_override;
	bool master_overridden = false;
	// A playback that plays or is paused: its changes of chain are the ones that count.
	bool has_live_playback() const;
	// The chain whose copy is heard now, which set_parameter() writes into.
	Ref<EffectChain> master_effects_in_use() const;
	// Sends the configuration's soft_clip and headroom_db to the playback.
	void sync_output_stage();
	// Connected to the configuration's "changed" signal: applies soft_clip,
	// headroom_db and reset_phase_on_note to the running player.
	void on_configuration_changed();
	// Takes a new playback from the stream after (re)starting it.
	void acquire_playback();
	// Builds the context for a note. Needs a playback.
	Ref<SynthNoteContext> prepare_note();
	// The parameters a name stands for: of the pooled voices, or for "master.fx<i>.<param>"
	// of the playback's master chain. Null for an unknown name.
	std::shared_ptr<SynthParameterSet> resolve_targets(const String &p_name, int64_t p_frame = -1);
	// The configuration's own parameter for "fx<i>.<param>" of its master chain.
	Ref<ModulatedParameter> resolve_master_parameter(const String &p_effect_name) const;
	Ref<ModulatedParameter> resolve_configuration_parameter(const String &p_name) const;
	SynthTarget resolve_master_target(const String &p_effect_name) const;
	static void write_configuration(const SynthTarget &p_target, float p_value);
	// Queues one SET_PARAMETER or RAMP_PARAMETER for p_name; does nothing for an unknown name.
	void queue_parameter(int p_type, const String &p_name, float p_value, int64_t p_frame, int64_t p_ramp_frames, const char *p_what);
	bool queue_context_event(const Ref<SynthNoteContext> &p_context, int p_type, float p_note, float p_velocity);
	bool queue_note_expression(const Ref<SynthNoteContext> &p_context, int p_lane, float p_value, int64_t p_frame, int64_t p_ramp_frames, const char *p_what);

protected:
	static void _bind_methods();
	static void _bind_host_methods();
	static void _bind_tempo_methods();
	void _notification(int p_what);
	// Only notes writes to `bus` and returns false, so that the engine still applies them.
	bool _set(const StringName &p_name, const Variant &p_value);

public:
	// What the synth costs: the current playback's load and voices, 0 while the
	// player is stopped or paused. Asking creates nothing.
	float get_dsp_load() const;
	float get_dsp_load_peak() const;
	int get_active_voice_count() const;
	Dictionary get_stats() const;

	// The level of the synth's output, before the node's volume and bus.
	void set_meter_enabled(bool p_enabled);
	bool is_meter_enabled() const { return meter_enabled; }
	void set_meter_release_ms(float p_ms);
	float get_meter_release_ms() const { return meter_release_ms; }
	float get_level() const { return read_meter(SynthMeter::LEVEL); }
	float get_peak() const { return read_meter(SynthMeter::PEAK); }
	float get_band_level(MeterBand p_band) const;

	AudioSynthPlayer();
	~AudioSynthPlayer();

	void _ready() override;
	virtual void _process(double delta) override;

	void set_configuration(const Ref<SynthConfiguration> &p_config);
	Ref<SynthConfiguration> get_configuration() const;

	// The AudioStreamPlayer2D or 3D the synth is heard through; empty or null for
	// the synth's own, non-positional output.
	void set_host_path(const NodePath &p_path);
	NodePath get_host_path() const { return host_path; }
	void set_host(Node *p_host);
	Node *get_host() const { return find_host(); }
	PackedStringArray _get_configuration_warnings() const override;

	// Polyphony management
	void set_polyphony(int p_polyphony);
	int get_polyphony() const;
	void set_steal_policy(StealPolicy p_policy);
	StealPolicy get_steal_policy() const { return steal_policy; }
	void set_load_shedding(bool p_enabled);
	bool is_load_shedding() const { return load_shedding; }

	Ref<SynthNoteContext> get_context();

	// The tuning of the notes sent from now on; null is equal temperament.
	void set_tuning(const Ref<SynthTuning> &p_tuning) { tuning_slot->set(p_tuning); }
	Ref<SynthTuning> get_tuning() const { return tuning_slot->get(); }
	// The note at which a key sent now sounds. For every way a note is sent, once.
	float tuned_note(float p_note) const;

	// The tempo of the stream in BPM, for what is in beats (LFO.sync, delay_beats).
	// A change while playing keeps the beat position.
	void set_tempo(double p_bpm);
	double get_tempo() const { return tempo; }
	// From p_frame on (a mixed_frames value) the tempo is p_bpm, and p_beat is the
	// position there, also for a frame in the past.
	bool schedule_tempo(double p_bpm, int64_t p_frame, double p_beat);

	// Frames the player's playback has mixed (the audio clock). 0 until the playback exists.
	int64_t get_mixed_frames() const;
	// Events the current playback applied after their frame, or refused because too many were
	// waiting (a refused note counts all of its events). restart_stream() makes a new playback,
	// so it counts from 0 again.
	int64_t get_late_event_count() const;
	// Notes of the current playback that were cut off, or with STEAL_DROP_NEW not
	// played, because every voice was busy. Counted when the new note starts.
	int64_t get_stolen_note_count() const;
	int64_t get_shed_note_count() const;
	// Counters of the current playback (0 until it exists): output samples the
	// clip stage had to limit, and NaN/inf samples silenced.
	int64_t get_clipped_sample_count() const;
	// Bad samples silenced by the output guards: NaN, inf and, in a voice,
	// anything over OutputStage::RUNAWAY_LIMIT. A bad voice sample counts once,
	// a bad master bus sample once per channel.
	int64_t get_non_finite_sample_count() const;
	// True while the current playback leaves the master effect chain out because
	// it ran away (see SynthMasterBus); the voices play dry meanwhile.
	bool is_master_chain_bypassed() const;
	// Ramps of the current playback that found the ramp table full and jumped to their target.
	int64_t get_ramp_overflow_count() const;
	// Events that can be queued now. A note takes 2 (3 with an off_frame) plus one per control,
	// a parameter change or a ramp one, a gain ramp one.
	int get_free_event_slots() const;
	// Queues a note: START_NOTE at p_on_frame, one SET_NOTE_PARAMETER at p_on_frame per entry of
	// p_controls, NOTE_ON at p_on_frame, and NOTE_OFF at p_off_frame when p_off_frame >= 0.
	// p_controls maps parameter name (String) to value (int or float). Returns null on error.
	// All or nothing: when the events do not all fit, none is queued.
	// The voice is chosen on the audio thread at p_on_frame. A per-note control stays on that
	// voice for later notes until it is overwritten: send a control with every note.
	Ref<SynthNoteContext> schedule_note(float p_note, float p_velocity, int64_t p_on_frame, int64_t p_off_frame, const Dictionary &p_controls = Dictionary());
	// Moves from the master effects in use to p_chain (null: none) over p_seconds.
	// The configuration is not changed: the chain is this player's until a
	// configuration is assigned.
	void crossfade_master_effects(const Ref<EffectChain> &p_chain, float p_seconds = 1.0f);
	// The same from p_frame on, over p_fade_frames.
	bool schedule_master_effects(const Ref<EffectChain> &p_chain, int64_t p_frame, int64_t p_fade_frames = 0);
	// The chain asked for last: theirs, else the configuration's.
	Ref<EffectChain> get_master_effects() const;
	// Queues a SET_PARAMETER at p_frame for the parameter p_name on every pooled voice engine,
	// or for "master.fx<i>.<param>" on the master chain.
	// Unlike set_parameter() it does not change the configuration's base value.
	void schedule_parameter(const String &p_name, float p_value, int64_t p_frame);
	// Like schedule_parameter(), but the value moves to p_value over p_ramp_frames frames from
	// p_frame on, starting from what it is there (see SynthParameterRamps). 0 frames is a step.
	void schedule_parameter_ramp(const String &p_name, float p_value, int64_t p_frame, int64_t p_ramp_frames);
	// Queues a gain ramp on this player's playback: the player's output gain goes linearly from its
	// current value to p_gain over p_ramp_frames frames starting at p_frame (a mixed_frames value,
	// as for schedule_note). p_ramp_frames = 0 is a step. p_gain is clamped to [0, 4]. Initial gain 1.
	// restart_stream() makes a new playback, so the gain is back to 1.0 afterwards.
	void schedule_gain_ramp(float p_gain, int64_t p_frame, int p_ramp_frames, int p_stage = 0);
	void schedule_pitch_scale_ramp(float p_scale, int64_t p_frame, int p_ramp_frames);
	bool schedule_silence(int64_t p_frame = -1);
	// True if p_name resolves to a parameter: an engine parameter ("pitch", ...), "fx<i>.<param>"
	// or "master.fx<i>.<param>".
	// Uses a pooled voice engine when one exists, otherwise a temporary engine built from the
	// configuration (main thread, no side effects). False with no configuration.
	bool has_parameter(const String &p_name) const;
	// Stops and restarts the stream and re-acquires the new playback, so a caller can restart
	// several players inside one AudioServer.lock()/unlock() and have their counters equal.
	void restart_stream();

	void play_note_on_context(const Ref<SynthNoteContext> &p_context, float p_note, float p_velocity);
	void play_note_off_context(const Ref<SynthNoteContext> &p_context);
	// Sends expression slot p_slot, or the pitch bend, of one note of this player
	// to a value over p_ramp_frames frames from p_frame on (-1: the next block).
	// False when nothing was queued.
	bool schedule_note_expression(const Ref<SynthNoteContext> &p_context, int p_slot, float p_value, int64_t p_frame = -1, int64_t p_ramp_frames = 0);
	bool schedule_note_bend(const Ref<SynthNoteContext> &p_context, float p_semitones, int64_t p_frame = -1, int64_t p_ramp_frames = 0);
	double get_synth_sample_rate() const { return sample_rate; }
	void stop_all_notes();
	// Releases every voice at p_frame (-1: now), also with a host, where
	// get_stream_playback() is not the synth's own. False when the queue is full.
	bool schedule_release_all(int64_t p_frame = -1);

	void set_parameter(const String &p_name, float p_value);

	// Macros (see SynthMacro). set_macro() may be called every frame: it queues
	// no event, and the last value before a mix wins. Values are clamped to 0..1.
	// False for a name the configuration does not have; the value is remembered
	// for a configuration that has it.
	bool set_macro(const String &p_name, float p_value);
	// The value the macro is on its way to; 0 for a name never seen.
	float get_macro(const String &p_name) const;
	bool has_macro(const String &p_name) const;
	PackedStringArray get_macro_names() const;
	// The same change from p_frame on, as an event: for a change on the beat, and
	// for a result an offline render can repeat.
	bool schedule_macro(const String &p_name, float p_value, int64_t p_frame);
};

} // namespace godot

VARIANT_ENUM_CAST(AudioSynthPlayer::StealPolicy);
VARIANT_ENUM_CAST(AudioSynthPlayer::MeterBand);
