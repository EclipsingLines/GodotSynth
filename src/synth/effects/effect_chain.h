#ifndef EFFECT_CHAIN_H
#define EFFECT_CHAIN_H

#include "../core/synth_note_context.h"
#include "synth_audio_effect.h"
#include <cstdint>
#include <godot_cpp/classes/resource.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <vector>

namespace godot {

class EffectChain : public Resource {
	GDCLASS(EffectChain, Resource)

private:
	TypedArray<SynthAudioEffect> effects;
	float sample_rate = 44100.0f;

	// Raw pointers to `effects` for the audio thread, so process_sample()
	// doesn't go through Variant for every effect on every sample. `effects`
	// owns them. Rebuilt on the main thread by set_effects(), add_effect() and
	// set_sample_rate() (engines call it when the chain is attached, which
	// also picks up edits made in place to the get_effects() array).
	std::vector<SynthAudioEffect *> effect_ptrs;

	// Stereo (master chain) only: for each effect that isn't is_stereo(), a
	// second copy that processes the right channel. Null for stereo effects.
	std::vector<Ref<SynthAudioEffect>> right_copies;
	bool stereo_prepared = false;

	// OutputStage::magnitude_bits() peaks since take_levels(): the input first,
	// then the signal after each effect (both channels in stereo). A saturating
	// effect can hide a runaway from whoever only sees the end of the chain.
	std::vector<uint32_t> stage_peaks;
	// The largest finite value of each since the last reset. An echo rings on
	// after its input has gone quiet, so this is what an output is compared with.
	std::vector<uint32_t> stage_highs;

	// Audio thread: see fade_input_out().
	int input_fade = 0; // Samples the fade takes, 0: the input goes in as it is
	int input_left = 0;
	float next_input_gain() {
		if (input_left <= 0) {
			return 0.0f;
		}
		return (float)input_left-- / (float)input_fade;
	}

	void rebuild_effect_ptrs();
	void clear_stage_peaks();

protected:
	static void _bind_methods();

public:
	EffectChain();
	~EffectChain();

	int get_effect_count() const;
	// Audio thread.
	bool is_empty() const { return effect_ptrs.empty(); }
	void set_effects(const TypedArray<SynthAudioEffect> &p_effects);

	TypedArray<SynthAudioEffect> get_effects() const;

	// Add a single effect to the chain
	void add_effect(const Ref<SynthAudioEffect> &effect);

	// Get the maximum tail length from all effects in the chain
	float get_max_tail_length() const;

	// How long the chain as a whole rings after its input stops. The effects are
	// in series, so their tails (and the waits between their echoes) add up.
	// Audio thread.
	float get_tail_length() const;
	// The longest a sound can stay inside the chain before it next comes out
	// (SynthAudioEffect::get_echo_gap()). Audio thread.
	float get_echo_gap() const;
	// The effects' gaps added up, and in r_muting whether the gap is the longer of
	// that and the tail length (for a caller that already knows the tail).
	float get_echo_sum(bool &r_muting) const;

	// Create a duplicate of this effect chain with new effect instances
	Ref<EffectChain> duplicate() const;

	// Main thread only: passes the sample rate to every effect in the chain.
	void set_sample_rate(float p_sample_rate);
	float get_sample_rate() const;
	// Audio thread: the tempo for every effect, the right-channel copies too.
	void set_tempo(double p_bpm);

	struct Levels {
		bool processed = false; // Something other than silence went through
		bool runaway = false; // A finite peak above OutputStage::RUNAWAY_LIMIT
		bool non_finite = false; // NaN or inf
		bool steep = false; // An effect's output is over STEEP_GAIN times its largest input
	};
	// Audio thread: what the samples since the last call reached between the
	// effects. Allocates nothing.
	Levels take_levels();

	float process_sample(const float &sample, const Ref<SynthNoteContext> &context);
	// Audio thread: from the next sample on the input falls to nothing in
	// p_samples, while the effects go on (a drum kit's choke). open_input()
	// lets it through again.
	void fade_input_out(int p_samples) { input_fade = input_left = p_samples > 0 ? p_samples : 1; }
	void open_input() { input_fade = input_left = 0; }
	void reset();
	// Audio thread: reset() without touching Godot's containers. Clears the
	// state of every effect in the signal path, including the right-channel
	// copies. Allocates nothing.
	void reset_realtime();
	// Audio thread: SynthAudioEffect::note_start() on every effect in the chain.
	// For per-voice chains; the master chain has no note starts.
	void note_start();
	// Audio thread: reset_realtime() for a seeded note, by SynthAudioEffect::reset_for_seed().
	void reset_for_seed();
	// Audio thread: SynthAudioEffect::follows_pitch() of any effect.
	bool follows_pitch() const {
		for (const SynthAudioEffect *effect : effect_ptrs) {
			if (effect->follows_pitch()) {
				return true;
			}
		}
		return false;
	}
	// Audio thread: AudioStreamGeneratorEngine::note_takeover() for the effects.
	void note_takeover();

	// The copy that processes the right channel of effect p_index (an index into
	// get_effects() of a chain without empty entries), or null.
	Ref<SynthAudioEffect> get_right_copy(int p_index) const;

	// Main thread: gets the chain ready for process_stereo() (creates the
	// right-channel copies, which allocates). Call after set_sample_rate().
	void prepare_stereo();
	// Audio thread: runs the chain on one stereo frame. prepare_stereo() must
	// have been called.
	void process_stereo(float &left, float &right, const Ref<SynthNoteContext> &context);
};

} // namespace godot

#endif // EFFECT_CHAIN_H
