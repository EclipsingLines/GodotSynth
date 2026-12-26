#pragma once
#include "../core/audio_stream_generator_engine.h"
#include "../core/modulated_parameter.h"
#include "../core/note_ending.h"
#include "../core/wave_helper.h"
#include <memory>

// Kept out of line and apart from the code of a plain voice, which measured
// slower when this code lay among it.
#if defined(__GNUC__)
#define SYNTH_COLD __attribute__((noinline, cold))
// What runs every sample: apart too, but not optimised for size.
#define SYNTH_APART __attribute__((noinline))
#else
#define SYNTH_COLD
#define SYNTH_APART
#endif

namespace godot {

class VAOscillatorEngine : public AudioStreamGeneratorEngine {
	GDCLASS(VAOscillatorEngine, AudioStreamGeneratorEngine);

private:
	WaveHelper::WaveType bottom_waveform;
	WaveHelper::WaveType middle_waveform;
	WaveHelper::WaveType top_waveform;
	float phase;
	// Half-rate phase for SUB_SQUARE (an octave below the note).
	float sub_phase;
	// One phase per detuned saw for SUPER_SAW.
	float super_phases[WaveHelper::SUPER_SAW_VOICES];
	Dictionary parameters;

	// Raw pointers to the four parameters the render loop reads, so it never
	// looks them up in `parameters` (a Variant-keyed Dictionary). `parameters`
	// owns them; set_parameter() keeps these in sync. Engines are configured
	// on the main thread before the audio thread uses them.
	ModulatedParameter *param_waveform = nullptr;
	ModulatedParameter *param_amplitude = nullptr;
	ModulatedParameter *param_pitch = nullptr;
	ModulatedParameter *param_pulse_width = nullptr;

	// Audio thread, on a note's first block, after its controls are set.
	void apply_seed();
	float next_seeded_noise() const;

	NoteEnding ending;
	// Samples since the last modulation update. Counted per note, so that the
	// updates fall on the same samples however the note is cut into blocks.
	int mod_counter = 0;
	// What the last update saw: a change updates at once.
	bool mod_note_on = false;
	float mod_bases[4] = {};

	// The copies of a unison voice (more than one). Apart from the engine, which a
	// voice without them does not pay for.
	struct Unison {
		static constexpr int MAX_COPIES = 7;
		int count = MAX_COPIES;
		float phase[MAX_COPIES] = {};
		float sub_phase[MAX_COPIES] = {};
		float ratio[MAX_COPIES] = {};
		// Each copy's share of the two sides, and its way to a new spread.
		float left[MAX_COPIES] = {};
		float right[MAX_COPIES] = {};
		float left_step[MAX_COPIES] = {};
		float right_step[MAX_COPIES] = {};
		float left_goal[MAX_COPIES] = {};
		float right_goal[MAX_COPIES] = {};
		int steps = 0; // Samples left of the way there
		// What the ratios, gains and offset below were made from.
		float detune = 0.0f;
		float spread = 0.0f;
		float dc_morph = 0.0f;
		float dc_pulse_width = 0.0f;
		float dc = 0.0f; // Mean of the blend of the copied waveforms
		float bases[2] = {};
		bool fresh = true; // Nothing of the note rendered yet
		bool bad = false; // Detune or spread is NaN
		float fade_right[1024] = {}; // The right side of steal_fade
	};
	std::unique_ptr<Unison> unison;
	ModulatedParameter *param_unison_detune = nullptr;
	ModulatedParameter *param_unison_spread = nullptr;

	// Oscillator B and the noise types that keep state. Apart from the engine,
	// like the unison copies; a voice with either renders through extra_sample().
	struct Extra {
		static constexpr int MAX_COPIES = Unison::MAX_COPIES;
		// The noise of the voice, one for A's slots and one for B.
		struct Noise {
			uint32_t rng = 1;
			float pink[7] = {};
			float brown = 0.0f;
			// Sample and hold: its clock, the value held, the one after it and
			// the PolyBLEP left for the next sample.
			float clock = 0.0f;
			float held = 0.0f;
			float next = 0.0f;
			float pending = 0.0f;
		};
		Noise noise_a;
		Noise noise_b;
		float brown_pole = 0.0f;
		float brown_gain = 0.0f;

		bool osc_b = false;
		bool sync = false;
		WaveHelper::WaveType wave = WaveHelper::SAW;
		ModulatedParameter *param_pitch = nullptr;
		ModulatedParameter *param_mix = nullptr;
		ModulatedParameter *param_ring = nullptr;
		ModulatedParameter *param_fm = nullptr;
		// From the parameters, at each update.
		float pitch = 0.0f;
		float ratio = 1.0f; // B's frequency over A's
		float mix = 0.0f;
		float ring = 0.0f;
		float depth = 0.0f; // Peak phase deviation of A, in cycles
		float bases[4] = {};
		bool bad = false; // One of them is NaN or infinite

		// The mean of a synced B as it is played: with A's, what the unison copies
		// share and what is taken out of each and added once. And the ratio and
		// pulse width it was worked out from.
		float mean_b = 0.0f;
		float mean_from[2] = { -1.0f, -1.0f };

		float phase[MAX_COPIES] = {};
		float pending[MAX_COPIES] = {}; // PolyBLEP left for the next sample
		float last_shift[MAX_COPIES] = {}; // A's phase modulation a sample ago
		bool fresh_phase = true;
		bool fresh_shift = true;
	};
	// Main thread: makes or drops `extra` as the settings need.
	void refresh_extra();
	SYNTH_COLD void update_extra(const Ref<SynthNoteContext> &context);
	void reset_extra_phases();
	SYNTH_COLD void update_shared_means();
	void seed_extra();
	SYNTH_APART float next_colour(Extra::Noise &p_noise, WaveHelper::WaveType p_type, float p_increment);
	SYNTH_APART float next_osc_b(int p_copy, float p_phase_a, float p_increment_a, float p_pulse_width);
	// One sample of the oscillators of all copies; moves B on, not A.
	SYNTH_APART void extra_sample(float morph_position, float pulse_width, float phase_increment, float &r_left, float &r_right);

	// The render loop. UNISON: two sides into `out` and `right`, or their mean into
	// `out` when `right` is null. EXTRA: oscillator B or voice noise.
	template <bool UNISON, bool EXTRA>
	void render_block(float *out, float *right, int frames, const Ref<SynthNoteContext> &context, bool use_fast_pitch);
	void update_unison(const Ref<SynthNoteContext> &context);
	void unison_sample(float morph_position, float pulse_width, float &r_left, float &r_right);
	void advance_unison(float phase_increment);
	void next_fade_stereo(float &r_left, float &r_right);

	void reset_copy_phases();

	void restart_note();
	// Phase increment of the note's pitch at its current time.
	_NO_INLINE_ float pitch_increment(const Ref<SynthNoteContext> &context, bool use_fast_pitch) const;
	// The pitch parameter's value, where it has a modulation source.
	SYNTH_COLD float modulated_pitch(const Ref<SynthNoteContext> &context) const;

	// Phase increment of the current block, for PolyBLEP. A seeded note with a
	// modulated pitch keeps it from block to block, not finite if that is bad.
	float phase_dt = 0.0f;

	// The fade of a note this engine was taken from: its oscillator, rendered
	// ahead and added to the next note's before the effects. A ring buffer.
	static constexpr float STEAL_FADE_SECONDS = 0.003f;
	static constexpr int STEAL_FADE_CAPACITY = 1024; // 3 ms up to 341 kHz
	float steal_fade[STEAL_FADE_CAPACITY] = {};
	int fade_start = 0;
	int fade_frames = 0; // Samples still to play
	float last_gain = 0.0f; // What the oscillator was last multiplied by

	float next_fade_sample() {
		if (fade_frames == 0) {
			return 0.0f;
		}
		const float sample = steal_fade[fade_start];
		steal_fade[fade_start] = 0.0f;
		fade_start = (fade_start + 1) % STEAL_FADE_CAPACITY;
		fade_frames--;
		return sample;
	}

	// Cache for frequently used values
	float cached_morph_position;
	float cached_amplitude;
	float cached_pulse_width;
	// The members of a seed take no more room than unused ones left: a larger
	// engine measured slower.
	// State of this voice's own noise generator, for a note with a "seed": the
	// same seed then gives the same noise. 0 means no seed, so the shared
	// generator of WaveHelper is used.
	mutable uint32_t noise_state = 0;
	int mod_update_rate;
	ModulatedParameter *param_seed = nullptr;
	// Last, so that what a plain note reads stays where it was.
	std::unique_ptr<Extra> extra;
	bool osc_b = false;
	bool osc_b_sync = false;
	WaveHelper::WaveType osc_b_waveform = WaveHelper::SAW;

protected:
	static void _bind_methods();

	// Helper method to get the frequency for a MIDI note
	float get_frequency_for_note(float note) const;

	// Sample of one waveform slot at the oscillator's current phases.
	float get_wave_sample(WaveHelper::WaveType type, float pulse_width) const;

	// The sample of a slot in the blend, or 0 without computing it when its
	// weight is zero.
	float get_blend_sample(WaveHelper::WaveType type, float pulse_width, bool heard) const;

	// Helper method to get a sample from the morphed waveform
	float get_morphed_sample(float morph_position, float pulse_width) const;

	// The same with this voice's own noise, for a note with a seed.
	float get_seeded_sample(float morph_position, float pulse_width) const;

	// Advance all phase accumulators by one sample.
	void advance_phases(float phase_increment);

	void reset_phases();

public:
	VAOscillatorEngine();
	virtual ~VAOscillatorEngine();

	void set_bottom_waveform(WaveHelper::WaveType p_type);
	WaveHelper::WaveType get_bottom_waveform() const;

	void set_middle_waveform(WaveHelper::WaveType p_type);
	WaveHelper::WaveType get_middle_waveform() const;

	void set_top_waveform(WaveHelper::WaveType p_type);
	WaveHelper::WaveType get_top_waveform() const;

	void set_mod_update_rate(int p_rate);
	int get_mod_update_rate() const;

	// Parameter management - using the base class implementation
	virtual void set_parameter(const String &name, const Ref<ModulatedParameter> &param) override;
	virtual Ref<ModulatedParameter> get_parameter(const String &name) const override;
	virtual Dictionary get_parameters() const override;

	// Override base methods
	virtual PackedFloat32Array process_block(int buffer_size, const Ref<SynthNoteContext> &context, const bool &use_fast_pitch = true) override;
	virtual void render(float *out, int frames, const Ref<SynthNoteContext> &context, bool use_fast_pitch) override;
	virtual bool is_stereo() const override { return unison != nullptr; }
	virtual void render_stereo(float *left, float *right, int frames, const Ref<SynthNoteContext> &context, bool use_fast_pitch) override;

	// Main thread, before the engine plays.
	void set_osc_b(bool p_enabled);
	bool get_osc_b() const { return osc_b; }
	void set_osc_b_sync(bool p_sync);
	bool get_osc_b_sync() const { return osc_b_sync; }
	void set_osc_b_waveform(WaveHelper::WaveType p_type);
	WaveHelper::WaveType get_osc_b_waveform() const { return osc_b_waveform; }

	// Main thread, before the engine plays: copies of the oscillator, 1 to 7.
	void set_unison(int p_count);
	int get_unison() const { return unison ? unison->count : 1; }
	virtual void reset() override;
	virtual void reset_realtime() override;
	virtual void note_start() override;
	virtual bool can_take_over() const override { return true; }
	virtual bool can_glide() const override { return true; }
	virtual void fade_out_note() override;
	virtual bool is_fading() const override { return fade_frames > 0; }
	virtual void forget_output() override;

	// Create a duplicate of this engine
	virtual Ref<AudioStreamGeneratorEngine> duplicate() const override;

private:
	// See modulated_pitch(). Last, out of the way of what the render loop reads.
	mutable const SynthNoteContext *pitch_context = nullptr;
	mutable float pitch_held = 0.0f;
	mutable float pitch_base = 0.0f;
	mutable uint32_t pitch_changes = 0;
	mutable bool pitch_note_on = false;
	mutable bool pitch_unread = true;
};

} // namespace godot
