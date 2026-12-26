#pragma once
#include "../effects/effect_chain.h"
#include "synth_target.h"
#include <atomic>
#include <functional>
#include <godot_cpp/classes/resource.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <vector>

namespace godot {

class SynthNoteContext;
class ModulatedParameter;

class AudioStreamGeneratorEngine : public Resource {
	GDCLASS(AudioStreamGeneratorEngine, Resource);

protected:
	static void _bind_methods();
	float sample_rate = 44100.0f;
	Dictionary parameters;
	Ref<EffectChain> effect_chain;
	// Semitones added to every note's pitch: the player's rate scale. Audio thread.
	float pitch_offset = 0.0f;
	// What set_pitch_offset() was given, and this note's own variation: the two
	// add up to pitch_offset. Audio thread.
	float given_pitch_offset = 0.0f;
	float variation_offset = 0.0f;
	// SynthConfiguration's vary_pitch (in semitones), vary_volume and vary_tone.
	// Set on the main thread, read by the voice when a note starts.
	std::atomic<float> vary_pitch{ 0.0f };
	std::atomic<float> vary_volume{ 0.0f };
	std::atomic<float> vary_tone{ 0.0f };
	ModulatedParameter *seed_parameter = nullptr; // "seed", if the engine has one
	// A glide: a straight line in semitones from glide_from to 0 over
	// glide_frames samples (0 = none). Audio thread.
	float glide_offset = 0.0f;
	float glide_from = 0.0f;
	int64_t glide_frames = 0;
	int64_t glide_pos = 0;
	int64_t glide_length = 0; // Of the last set_glide(), also one from 0
	// The engine's parameters, kept flat so note_start() can walk them without
	// allocating. Every set_parameter() override refreshes it.
	std::vector<Ref<ModulatedParameter>> note_start_params;
	// Atomic: a player sets it while the audio thread may be starting a note.
	std::atomic<bool> reset_phase_on_note{ false };

	void refresh_note_start_params(const Dictionary &p_parameters);
	// Main thread: gets the effect chain of a stereo engine ready for two sides.
	void prepare_voice_chain();

public:
	AudioStreamGeneratorEngine();
	virtual ~AudioStreamGeneratorEngine();

	virtual PackedFloat32Array process_block(int buffer_size, const Ref<SynthNoteContext> &context, const bool &use_fast_pitch = true);

	// Audio thread: writes `frames` samples into `out`. This is what the mixer
	// calls. Engines should override it and not allocate. The default calls
	// process_block() and copies, which allocates, for engines that only
	// implement process_block().
	virtual void render(float *out, int frames, const Ref<SynthNoteContext> &context, bool use_fast_pitch);
	// Whether the voice has two sides of its own. Fixed once the engine plays.
	virtual bool is_stereo() const { return false; }
	// Audio thread: render() into two sides, for an engine that is_stereo().
	virtual void render_stereo(float *left, float *right, int frames, const Ref<SynthNoteContext> &context, bool use_fast_pitch);
	virtual void reset();
	// Audio thread: clears the DSP state after the voice produced NaN/inf, so
	// it can play again. Allocates nothing.
	virtual void reset_realtime();
	// Audio thread: the voice was reset without being mixed out, so the next
	// note has nothing to fade from. For engines that remember their output.
	virtual void forget_output() {}
	// Audio thread: the voice is about to be taken from a note that still
	// sounds. The engine must let that sound die away over a few milliseconds,
	// mixed into what it plays next, without a step. Comes before note_start().
	// Must not allocate.
	virtual void fade_out_note() {}
	// Audio thread: true while such a fade has samples left to play.
	virtual bool is_fading() const { return false; }
	// Audio thread: EffectChain::take_levels() of the voice's chain.
	virtual EffectChain::Levels take_effect_levels();

	// Audio thread, when a voice starts a new note: resets the modulation
	// sources of this engine's and its effects' parameters. Unlike reset(),
	// effect buffers are kept, so delay tails ring on. Must not allocate.
	// Engines with oscillator phase also restart it if reset_phase_on_note is set.
	virtual void note_start();

	// Audio thread, legato: a new note goes on in the sound of the one before.
	// The last note's own control values end; nothing else is reset.
	virtual void note_takeover();

	// Whether a note can take over the sound without a new attack, and whether
	// the pitch can glide.
	virtual bool can_take_over() const { return false; }
	virtual bool can_glide() const { return false; }

	// Audio thread: the next rendered sample is p_from semitones away from the
	// note, and the pitch reaches it after p_seconds. 0 for either: no glide.
	virtual void set_glide(float p_from, float p_seconds) {
		const float frames = p_seconds * sample_rate;
		if (frames >= 1.0f && p_from != 0.0f && p_from >= -256.0f && p_from <= 256.0f) {
			glide_from = glide_offset = p_from;
			glide_frames = (int64_t)(frames + 0.5f);
		} else {
			glide_from = glide_offset = 0.0f;
			glide_frames = 0;
		}
		glide_pos = 0;
		glide_length = frames >= 1.0f ? (int64_t)(frames + 0.5f) : 0;
	}
	// Audio thread: a glide about to start begins p_semitones further off.
	void shift_glide(float p_semitones) {
		if (glide_pos == 0 && glide_length > 0 && p_semitones != 0.0f) {
			glide_from = glide_offset = glide_from + p_semitones;
			glide_frames = glide_length;
		}
	}
	float get_glide_offset() const { return glide_offset; }

	void set_reset_phase_on_note(bool p_enabled) { reset_phase_on_note = p_enabled; }
	bool get_reset_phase_on_note() const { return reset_phase_on_note; }

	// Audio thread: see pitch_offset. Envelopes, LFOs and effects keep their timing.
	void set_pitch_offset(float p_semitones) {
		given_pitch_offset = p_semitones;
		pitch_offset = given_pitch_offset + variation_offset;
	}
	// Audio thread: the semitones the note that sounds is off by (vary_pitch).
	void set_variation_offset(float p_semitones) {
		variation_offset = p_semitones;
		pitch_offset = given_pitch_offset + variation_offset;
	}

	// How much each note may differ: cents, dB and octaves.
	void set_note_variation(float p_cents, float p_db, float p_octaves) {
		vary_pitch.store(p_cents * 0.01f, std::memory_order_relaxed);
		vary_volume.store(p_db, std::memory_order_relaxed);
		vary_tone.store(p_octaves, std::memory_order_relaxed);
	}
	void copy_note_variation(const AudioStreamGeneratorEngine &p_from) {
		vary_pitch.store(p_from.vary_pitch.load(std::memory_order_relaxed), std::memory_order_relaxed);
		vary_volume.store(p_from.vary_volume.load(std::memory_order_relaxed), std::memory_order_relaxed);
		vary_tone.store(p_from.vary_tone.load(std::memory_order_relaxed), std::memory_order_relaxed);
	}
	float get_vary_semitones() const { return vary_pitch.load(std::memory_order_relaxed); }
	float get_vary_volume() const { return vary_volume.load(std::memory_order_relaxed); }
	float get_vary_tone() const { return vary_tone.load(std::memory_order_relaxed); }
	ModulatedParameter *get_seed_parameter() const { return seed_parameter; }

	virtual void set_sample_rate(float p_sample_rate);
	float get_sample_rate() const;

	// Parameter management
	virtual void set_parameter(const String &name, const Ref<ModulatedParameter> &param);
	virtual Ref<ModulatedParameter> get_parameter(const String &name) const;
	virtual Dictionary get_parameters() const;

	// "fx<i>.<param>" -> parameter <param> of effect i of `p_chain`; invalid Ref if the name is not
	// of that form, i is out of range or the effect has no such parameter. Main thread only.
	static Ref<ModulatedParameter> resolve_effect_parameter(const Ref<EffectChain> &p_chain, const String &p_name);
	// Splits "fx<i>.<param>": returns true and fills r_index/r_param when p_name has the form
	// "fx" + 1..3 ASCII digits + "." + a non-empty parameter name. No other form matches
	// ("fx.cutoff", "fx0", "fx0.", "fxa.x", "fx1234.x", "FX0.cutoff" all return false).
	static bool parse_effect_name(const String &p_name, int &r_index, String &r_param);
	// "master.fx<i>.<param>": returns true and fills r_effect_name with "fx<i>.<param>",
	// the parameter of effect i of the master chain.
	static bool parse_master_name(const String &p_name, String &r_effect_name);
	// get_parameter(p_name), and when that finds nothing and p_name is "fx<i>.<param>", the
	// effect parameter of this engine's own effect chain. THE lookup for controls and
	// schedule_parameter; do not call get_parameter(name) directly for user-supplied names.
	virtual Ref<ModulatedParameter> resolve_parameter(const String &p_name) const;

	// What a name can stand for, beyond the parameters resolve_parameter() finds:
	// "<param>.amount" (of its modulation), "<param>.source.<field>" and
	// "<param>.note" (the base value, for one note only when a note's control).
	// p_find looks a parameter up. Main thread only.
	using ParameterLookup = std::function<Ref<ModulatedParameter>(const String &)>;
	static SynthTarget resolve_target_in(const ParameterLookup &p_find, const String &p_name);
	// Why resolve_target_in() found nothing, for a warning.
	static String describe_unknown_in(const ParameterLookup &p_find, const String &p_name);
	// resolve_target_in() over resolve_parameter().
	virtual SynthTarget resolve_target(const String &p_name) const;
	String describe_unknown(const String &p_name) const;

	// The engines inside this one (a layered sound), for whoever connects what
	// parameters and effects read. An entry can be null.
	virtual int get_part_count() const { return 0; }
	virtual Ref<AudioStreamGeneratorEngine> get_part(int p_index) const { return Ref<AudioStreamGeneratorEngine>(); }

	// Create a duplicate of this engine
	virtual Ref<AudioStreamGeneratorEngine> duplicate() const;

	// Audio thread: whether the voice has effects that can ring on after a note.
	bool has_effects() const { return effect_chain.is_valid() && !effect_chain->is_empty(); }

	// Get the maximum tail length from all effects
	virtual float get_tail_length() const;
	// Audio thread: the tempo the effects with a time in beats go by.
	virtual void set_tempo(double p_bpm);
	// Audio thread: the context time of the next sample render() puts out.
	virtual double get_next_sample_time(const SynthNoteContext &p_context) const { return p_context.get_absolute_time(); }
	// EffectChain::get_echo_sum() of the voice effects, 0 without any.
	virtual float get_echo_sum(bool &r_muting) const;

	// Effect chain management
	void set_effect_chain(const Ref<EffectChain> &p_chain);
	Ref<EffectChain> get_effect_chain() const;
	// Audio thread: the same without taking a reference.
	EffectChain *get_effect_chain_ptr() const { return effect_chain.ptr(); }
};

} // namespace godot
