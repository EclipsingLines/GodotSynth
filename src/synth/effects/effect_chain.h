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
	// Effects that are not enabled are left out, so that nothing on the audio
	// thread sees them. `effects` keeps them: fx<i> counts them.
	std::vector<SynthAudioEffect *> effect_ptrs;
	std::vector<int> effect_places; // Where each of effect_ptrs is in `effects`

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

	// Audio thread, a drum kit's choke: see fade_input_out(), begin_capture() and
	// add_input_tail(). input_altered: any of them is at work.
	bool input_altered = false;
	bool capturing = false;
	int input_fade = 0; // Samples the fade takes, 0: the input goes in as it is
	int input_left = 0;
	std::vector<float> tail_left; // What still has to go in, on top of the input
	std::vector<float> tail_right;
	int tail_at = 0;
	int tail_end = 0;
	// A voice chain, audio thread: the note's level (vary_volume), on its way to
	// input_goal over input_steps samples. On the input only, so that what rings
	// from earlier notes keeps its level.
	float input_gain = 1.0f;
	float input_goal = 1.0f;
	float input_step = 0.0f;
	int input_steps = 0;
	void update_input_altered() {
		input_altered = capturing || input_fade != 0 || tail_at < tail_end || input_gain != 1.0f || input_steps > 0;
	}
	float next_input_gain() {
		if (input_left <= 0) {
			return 0.0f;
		}
		return (float)input_left-- / (float)input_fade;
	}
	// One frame on its way in: false when it is not to go through the effects.
	bool alter_input(float &r_left, float &r_right) {
		if (input_steps > 0) {
			input_gain = --input_steps == 0 ? input_goal : input_gain + input_step;
			if (input_steps == 0) {
				update_input_altered();
			}
		}
		r_left *= input_gain;
		r_right *= input_gain;
		if (input_fade != 0) {
			const float gain = next_input_gain();
			r_left *= gain;
			r_right *= gain;
		}
		if (capturing) {
			return false;
		}
		if (tail_at < tail_end) {
			r_left += tail_left[tail_at];
			r_right += tail_right[tail_at];
			if (++tail_at == tail_end) {
				update_input_altered();
			}
		}
		return true;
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
	void fade_input_out(int p_samples) {
		input_fade = input_left = p_samples > 0 ? p_samples : 1;
		update_input_altered();
	}
	// Audio thread: the input is scaled by p_gain, reached over p_samples (0: at once).
	void set_input_gain(float p_gain, int p_samples) {
		input_goal = p_gain;
		if (p_samples > 0 && p_gain != input_gain) {
			input_steps = p_samples;
			input_step = (p_gain - input_gain) / (float)p_samples;
		} else {
			input_gain = p_gain;
			input_steps = 0;
		}
		update_input_altered();
	}
	void open_input() {
		input_fade = input_left = 0;
		update_input_altered();
	}
	// Audio thread: between these, process_sample() and process_stereo() give the
	// input back (faded, if it is) and leave the effects as they are.
	void begin_capture() {
		capturing = true;
		update_input_altered();
	}
	void end_capture() {
		capturing = false;
		update_input_altered();
	}
	// Main thread: room for add_input_tail().
	void reserve_input_tail(int p_samples);
	// Audio thread: samples that go into the effects on top of the next input.
	void add_input_tail(const float *p_left, const float *p_right, int p_samples);
	bool has_input_tail() const { return tail_at < tail_end; }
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
	// get_effects()), or null. A disabled effect has none.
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
