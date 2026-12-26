#ifndef FORMANT_ENGINE_H
#define FORMANT_ENGINE_H

#include "../core/audio_stream_generator_engine.h"
#include "../core/modulated_parameter.h"
#include "../core/note_ending.h"
#include "../core/synth_note_context.h"
#include "formant_params.h"
#include <cstdint>

namespace godot {

// One sung or growled voice: one to six sources (a band-limited glottal pulse
// train each, from shared tables) and breath noise, through a tilt filter into
// five parallel formant resonators. The mouth and the nose reshape those, and
// the hiss is a second noise that passes them by.
//
// Parameters are read every mod_update_rate samples, counted from the start of
// the note, so the output does not depend on the block size. Levels, pitches and
// filter gains move linearly in between.
class SynthFormantEngine : public AudioStreamGeneratorEngine {
	GDCLASS(SynthFormantEngine, AudioStreamGeneratorEngine);

public:
	static constexpr int MAX_SINGERS = 6;
	static constexpr int FORMANTS = 5;
	static constexpr int VOWELS = 5;

private:
	struct Singer {
		double phase = 0.0;
		float increment = 0.0f; // Cycles per sample, without the growl.
		float increment_step = 0.0f;
		float detune = 0.0f; // Semitones.
		float drift_phase = 0.0f, drift_rate = 0.0f; // Cycles and Hz.
		float vibrato_phase = 0.0f, vibrato_rate = 0.0f;
		float wander_phase = 0.0f; // Makes the vibrato's rate uneven.
		float gain = 0.0f, gain_step = 0.0f; // Fade in.
		float onset = 0.0f; // Seconds it comes in late.
		// Growl: what the period that is running was given.
		float period_factor = 1.0f;
		float period_gain = 1.0f;
		float gain_now = 1.0f; // Moves to period_gain.
		bool odd = false;
		uint32_t growl_state = 1;
	};

	// A state variable band-pass (trapezoidal), stable while it moves.
	struct Resonator {
		float a1 = 0.0f, a2 = 0.0f, a3 = 0.0f;
		float s1 = 0.0f, s2 = 0.0f;
		// The band-pass's share of the output, its damping (width over frequency)
		// included: that moves with the formant too, and must not step either.
		float gain = 0.0f, gain_step = 0.0f;
		float process(float p_input) {
			const float v3 = p_input - s2;
			const float v1 = a1 * s1 + a2 * v3;
			const float v2 = s2 + a2 * s1 + a3 * v3;
			s1 = 2.0f * v1 - s1;
			s2 = 2.0f * v2 - s2;
			return v1;
		}
	};

	Dictionary parameters;
	ModulatedParameter *params[FORMANT_PARAM_COUNT] = {};
	ModulatedParameter *param_seed = nullptr; // Not part of the sound.
	int singers = 1;
	int mod_update_rate = 8;

	NoteEnding ending;
	Singer voices[MAX_SINGERS];
	Resonator bank[FORMANTS];
	uint32_t notes = 0; // Each note of a voice draws its own noise.
	uint32_t noise_state = 1;
	int64_t samples = 0; // Since the note started.
	int64_t updated_at = 0; // Of the last control update.
	int counter = 0; // Samples to the next control update.
	bool was_note_on = false;
	bool fresh = true; // No control update in this note yet.
	bool sounding = false; // The note is running: false once it is over.
	float last_bases[FORMANT_PARAM_COUNT] = {};

	// Mouth and nose. formant_hertz and the rest stay those of the open mouth,
	// which the level correction is worked out from: a closed mouth is quieter.
	float mouth = 1.0f, nasal = 0.0f;
	float mouth_gain = 1.0f, mouth_step = 0.0f;
	bool colored = false; // The closing or the hiss changes the output.
	float mouth_key[2] = { 1.0f, 0.0f }; // Mouth and nasal of the resonators.
	// The resonators' formants while the mouth or the nose reshapes them, and
	// what brings those back to the open mouth's level, before the closing.
	float shaped_hertz[FORMANTS] = {};
	float shaped_width[FORMANTS] = {};
	float shaped_level[FORMANTS] = {};
	float shape_ratio = 1.0f;

	// The hiss: noise of its own through two band-passes ("sh", "s") or one
	// low-pass ("f"), added past the formants.
	struct HissBand {
		float s1 = 0.0f, s2 = 0.0f;
		float process(float p_input, float p_a1, float p_a2, float p_a3) {
			const float v3 = p_input - s2;
			const float v1 = p_a1 * s1 + p_a2 * v3;
			const float v2 = s2 + p_a2 * s1 + p_a3 * v3;
			s1 = 2.0f * v1 - s1;
			s2 = 2.0f * v2 - s2;
			return v1;
		}
	};
	float hiss = 0.0f, hiss_tone = 0.5f;
	float hiss_gain = 0.0f, hiss_step = 0.0f;
	HissBand hiss_bands[2];
	float hiss_low = 0.0f, hiss_low_coefficient = 0.0f;
	float hiss_a1 = 0.0f, hiss_a2 = 0.0f, hiss_a3 = 0.0f;
	float hiss_band_weight = 0.0f, hiss_norm = 0.0f;
	float hiss_key[3] = {}; // Tone, size and sample rate the filter is set for.
	uint32_t hiss_state = 1;

	// Smoothed knobs.
	float vowel = 0.0f, size = 1.0f, tension = 0.5f, breath = 0.0f, growl = 0.0f;
	float level = 0.0f, level_step = 0.0f;
	float voiced_gain = 1.0f, voiced_step = 0.0f;
	float noise_gain = 0.0f, noise_step = 0.0f;
	float pulse_depth = 0.0f; // How much the noise follows the glottis.
	float norm = 0.0f, norm_step = 0.0f, norm_goal = 0.0f;
	float noise_norm = 0.0f;
	// The voice and the noise go through the same tilt, apart: `norm` scales the
	// voice before the formants, so that what rings in them is at its level.
	float tilt_coefficient = 1.0f, tilt_state = 0.0f, air_state = 0.0f;
	float noise_coefficient = 1.0f, noise_low = 0.0f;
	float tilt_key[2] = {}; // Cutoff and sample rate of tilt_coefficient.
	float formant_key[3] = {}; // Vowel, size and first formant.
	// The table's formants for these, before a high note moves the first one up.
	float table_hertz[FORMANTS] = {};
	float table_level[FORMANTS] = {};
	// What the normalisation was last computed from: pitch, vowel, size,
	// tension, growl.
	float norm_key[7] = {}; // And mouth and nasal.
	int norm_age = 0;
	int norm_cost = 0; // Samples until a drift is followed again.
	int harmonics = 1; // In the source table in use.
	float formant_hertz[FORMANTS] = {};
	float formant_width[FORMANTS] = {};
	float formant_level[FORMANTS] = {};
	const float *table = nullptr;

	// The fade of a note this engine was taken from, rendered ahead and added to
	// what comes next, before the effects. A ring buffer.
	static constexpr int FADE_CAPACITY = 1024;
	float fade[FADE_CAPACITY] = {};
	int fade_start = 0;
	int fade_frames = 0;

	float read_parameter(FormantParam p_index, const Ref<SynthNoteContext> &p_context) const;
	// Whether something modulates the parameter or holds it off its default.
	bool is_moved(FormantParam p_index) const;
	void clear_state();
	void start_note(SynthNoteContext *p_context);
	void update_controls(const Ref<SynthNoteContext> &p_context);
	void update_formants(float p_size);
	void tune_formants(float p_first);
	// Formant p_index as the mouth and nose leave it, for a note at p_hertz.
	void shape_formant(int p_index, float p_note_hertz, float &r_hertz, float &r_width, float &r_level) const;
	void tune_hiss();
	void update_mouth(float p_inv_period);
	float next_hiss();
	// Returns the mean pitch of the singers, vibrato included.
	float update_singers(float p_note, float p_vibrato);
	float compute_norm(float p_hertz, const float *p_formants, const float *p_widths, const float *p_levels);
	void start_period(Singer &p_singer);
	float next_sample();
	float next_fade_sample();

protected:
	static void _bind_methods();

public:
	SynthFormantEngine();
	virtual ~SynthFormantEngine();

	// Main thread, before the engine plays.
	void set_singers(int p_count) { singers = CLAMP(p_count, 1, MAX_SINGERS); }
	int get_singers() const { return singers; }

	void set_mod_update_rate(int p_rate) { mod_update_rate = CLAMP(p_rate, 1, 64); }
	int get_mod_update_rate() const { return mod_update_rate; }

	virtual void set_parameter(const String &p_name, const Ref<ModulatedParameter> &p_param) override;
	virtual Ref<ModulatedParameter> get_parameter(const String &p_name) const override;
	virtual Dictionary get_parameters() const override;

	virtual PackedFloat32Array process_block(int buffer_size, const Ref<SynthNoteContext> &context, const bool &use_fast_pitch = true) override;
	virtual void render(float *out, int frames, const Ref<SynthNoteContext> &context, bool use_fast_pitch) override;
	virtual void reset() override;
	virtual void reset_realtime() override;
	virtual bool can_take_over() const override { return true; }
	virtual bool can_glide() const override { return true; }
	virtual void fade_out_note() override;
	virtual bool is_fading() const override { return fade_frames > 0; }
	virtual void forget_output() override;
	virtual Ref<AudioStreamGeneratorEngine> duplicate() const override;
};

} // namespace godot

#endif // FORMANT_ENGINE_H
