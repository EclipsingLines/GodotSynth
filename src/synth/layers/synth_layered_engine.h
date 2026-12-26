#ifndef SYNTH_LAYERED_ENGINE_H
#define SYNTH_LAYERED_ENGINE_H

#include "../core/audio_stream_generator_engine.h"
#include "../core/modulated_parameter.h"
#include "../core/synth_note_context.h"
#include "../core/synth_voice.h"
#include "synth_layer.h"
#include <vector>

namespace godot {

/**
 * @brief The voice engine of a SynthLayeredConfiguration: one engine per layer.
 *
 * Each layer is played by a SynthVoice of its own, so that its note endings and
 * effect tails work as in a plain voice, with a note context that follows the
 * outer note (same times, beats and release frame; its own pitch). The outer
 * note ends when the last layer's has, and the voice is kept while a layer
 * still rings out. The configuration's effect chain runs on the layers' sum.
 */
class SynthLayeredEngine : public AudioStreamGeneratorEngine {
	GDCLASS(SynthLayeredEngine, AudioStreamGeneratorEngine)

public:
	struct Part {
		Ref<AudioStreamGeneratorEngine> engine; // Null: the layer is empty
		Ref<ModulatedParameter> volume; // Linear gain
		int key_low = 0;
		int key_high = 127;
		float velocity_low = 0.0f;
		float velocity_high = 1.0f;
		float offset = 0.0f; // Semitones
		bool enabled = true;
		// A drum kit's piece (SynthDrumKitConfiguration).
		int key = -1; // The one note that plays it, -1: key_low to key_high
		Ref<ModulatedParameter> pan; // Null: the centre
		uint32_t choke = 0; // The bit of its choke group, 0 for none
		int salt = -1; // Sets its random numbers apart, -1: the part's index
		// Set by add_part().
		ModulatedParameter *seed = nullptr; // The layer's, null if it has none
		Ref<SynthVoice> voice;
		Ref<SynthNoteContext> context;
		float gain = 1.0f;
		bool left_out = false; // Its note is the silent one of a layer not played
		float left = 1.0f; // The gains of `pan`, on their way to it
		float right = 1.0f;
		int choke_left = 0; // Samples until a choked piece is silent
		bool choked = false; // Its choke group cut it off
	};

private:
	static constexpr int CHUNK = 512; // SynthAudioStreamPlayback::MIX_CHUNK
	static constexpr int GLIDE_STEP = 16;
	// How many of p_left frames the next render_chunk() takes.
	int next_chunk(int p_left) const;
	static constexpr double GAIN_SECONDS = 0.002;
	static constexpr double CHOKE_SECONDS = 0.005;

	std::vector<Part> parts;
	// Scratch for a layer's block, and for the mean of two sides.
	float layer_left[CHUNK];
	float layer_right[CHUNK];
	float mean_right[CHUNK];
	bool started = false; // A note was started since note_start()
	ModulatedParameter *param_seed = nullptr;
	// The outer context's `restarts` when its layers were started.
	uint32_t handled_restarts = 0;
	bool took_over = false; // By a legato note, since the last block
	bool kit = false; // The voice of a drum kit
	uint32_t choke_groups = 0; // Of all pieces
	// The playback starts the notes of this voice (start_due_note()), so that
	// the pieces they choke are cut off on the same sample.
	bool started_outside = false;
	bool stereo_part = false; // A part has two sides, or a pan off the centre
	mutable bool pan_moved = false; // Since then the voice has two sides
	int choke_length = 1; // CHOKE_SECONDS in samples
	// Audio thread, for a voice taken from a piece in its fade: what was left of
	// it, rendered ahead (preallocated, choke_length long). Pieces without
	// effects add up in tail_*, which goes into the sum of the pieces.
	std::vector<float> ahead_left, ahead_right, tail_left, tail_right;
	int tail_at = 0;
	int tail_end = 0;
	ModulatedParameter *param_pitch = nullptr;

	bool is_start_needed(const SynthNoteContext &p_context, uint32_t p_restarts) const;
	void start_new_note(SynthNoteContext *p_context);
	uint32_t start_layers(SynthNoteContext *p_context, uint32_t p_blocked);
	void end_choke(Part &r_part);
	void open_choke(Part &r_part);
	void take_choke(Part &r_part);
	void fade_ahead(Part &r_part);
	void reserve_choke(Part &r_part);
	bool parse_part_name(const String &p_name, int &r_index, String &r_rest) const;
	void render_chunk(float *left, float *right, int frames, const Ref<SynthNoteContext> &context, bool use_fast_pitch);

protected:
	static void _bind_methods();

public:
	// Main thread, before the engine plays. A kit's parts are its pieces.
	void set_kit() { kit = true; }
	bool is_kit() const { return kit; }
	// Main thread, before the effects are set: two sides from the start.
	void set_stereo() { stereo_part = true; }

	// Audio thread, for SynthAudioStreamPlayback. Whether any piece has a choke
	// group; whether a note waits to be started; starting it, without the pieces
	// of the groups in p_blocked (returns the groups it struck); and cutting off
	// what sounds of the groups in p_groups.
	bool has_choke_groups() const { return choke_groups != 0; }
	bool is_start_due(const SynthNoteContext &p_context);
	uint32_t start_due_note(SynthNoteContext *p_context, uint32_t p_blocked);
	void choke(uint32_t p_groups);

	// Main thread, before the engine plays.
	void add_part(const Part &p_part);

	virtual int get_part_count() const override { return (int)parts.size(); }
	virtual Ref<AudioStreamGeneratorEngine> get_part(int p_index) const override { return parts[p_index].engine; }
	virtual void set_parameter(const String &p_name, const Ref<ModulatedParameter> &p_param) override;
	// Overridden to be bound here, as in the other engines.
	virtual Ref<ModulatedParameter> get_parameter(const String &p_name) const override { return AudioStreamGeneratorEngine::get_parameter(p_name); }
	virtual Dictionary get_parameters() const override { return AudioStreamGeneratorEngine::get_parameters(); }

	virtual PackedFloat32Array process_block(int buffer_size, const Ref<SynthNoteContext> &context, const bool &use_fast_pitch = true) override;
	virtual void render(float *out, int frames, const Ref<SynthNoteContext> &context, bool use_fast_pitch) override;
	virtual bool is_stereo() const override;
	virtual void render_stereo(float *left, float *right, int frames, const Ref<SynthNoteContext> &context, bool use_fast_pitch) override;

	virtual void reset() override;
	virtual void reset_realtime() override;
	virtual void forget_output() override;
	virtual void fade_out_note() override;
	// Also while a layer still sounds, so that the voice is not left early.
	virtual bool is_fading() const override;
	virtual void note_start() override;
	virtual void note_takeover() override;
	virtual bool can_take_over() const override;
	virtual bool can_glide() const override;
	virtual void set_glide(float p_from, float p_seconds) override;
	virtual void set_sample_rate(float p_sample_rate) override;
	virtual void set_tempo(double p_bpm) override;
	virtual EffectChain::Levels take_effect_levels() override;
	virtual float get_tail_length() const override;
	virtual float get_echo_sum(bool &r_muting) const override;

	virtual Ref<ModulatedParameter> resolve_parameter(const String &p_name) const override;
	virtual SynthTarget resolve_target(const String &p_name) const override;

	virtual Ref<AudioStreamGeneratorEngine> duplicate() const override;
};

} // namespace godot

#endif // SYNTH_LAYERED_ENGINE_H
