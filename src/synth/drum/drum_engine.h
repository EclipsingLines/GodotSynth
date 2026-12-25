#ifndef DRUM_ENGINE_H
#define DRUM_ENGINE_H

#include "../core/audio_stream_generator_engine.h"
#include "../core/modulated_parameter.h"
#include "../core/synth_note_context.h"
#include "../mod/adsr/adsr.h"
#include "drum_params.h"
#include <cmath>
#include <cstdint>

namespace godot {

// One drum voice. A hit is a one-shot: it rings for its own decay, ignores
// note-off and then ends the note, after 1.5 times `decay` (-90 dB; very short
// hits wait for the DC filter), or when an envelope on `amplitude` has closed.
//
// Coefficients are updated every mod_update_rate samples, counted from the start
// of the hit, so the output does not depend on the block size.
class SynthDrumEngine : public AudioStreamGeneratorEngine {
	GDCLASS(SynthDrumEngine, AudioStreamGeneratorEngine);

public:
	enum Model {
		MODEL_KICK,
		MODEL_SNARE,
		MODEL_CLOSED_HAT,
		MODEL_OPEN_HAT,
		MODEL_CLAP,
		MODEL_TOM,
		MODEL_RIMSHOT,
		MODEL_COWBELL,
		MODEL_CYMBAL,
		MODEL_COUNT
	};

	static constexpr int OSCILLATORS = 6;

private:
	// A value that moves to its target over a few milliseconds, linearly inside a
	// control period, so that a change on a sounding hit makes no step.
	struct Glide {
		float value = 0.0f;
		float goal = 0.0f;
		float step = 0.0f;
		float offset = 0.0f; // What is left of a change under an envelope.
		float low = 0.0f, high = 0.0f; // The parameter's settings, see follow().
		void snap(float p_value) {
			value = goal = p_value;
			step = offset = 0.0f;
		}
		// An envelope is smooth already and its value is taken as it is. Only a
		// change of the parameter's settings (p_changed) dies away over time.
		void follow(float p_target, bool p_changed, float p_coefficient, float p_inv_period) {
			if (p_changed) {
				offset = goal - p_target;
			}
			const float next = std::fabs(offset) < 1.0e-5f ? 0.0f : offset * (1.0f - p_coefficient);
			value = p_target + offset;
			step = (next - offset) * p_inv_period;
			goal = p_target + next;
			offset = next;
		}
		void aim(float p_target, float p_coefficient, float p_inv_period) {
			value = goal;
			goal += p_coefficient * (p_target - goal);
			if (std::fabs(p_target - goal) < 1.0e-5f) {
				goal = p_target;
			}
			step = (goal - value) * p_inv_period;
		}
		void advance() { value += step; }
	};

	// A state variable filter (trapezoidal), stable while its cutoff moves.
	struct Filter {
		float a1 = 0.0f, a2 = 0.0f, a3 = 0.0f, k = 1.0f;
		float s1 = 0.0f, s2 = 0.0f;
		float band = 0.0f, high = 0.0f;
		void set(float p_hertz, float p_q, float p_sample_rate);
		void process(float p_input) {
			const float v3 = p_input - s2;
			const float v1 = a1 * s1 + a2 * v3;
			const float v2 = s2 + a2 * s1 + a3 * v3;
			s1 = 2.0f * v1 - s1;
			s2 = 2.0f * v2 - s2;
			band = v1 * k;
			high = p_input - k * v1 - v2;
		}
		void clear() { s1 = s2 = band = high = 0.0f; }
	};

	Model model = MODEL_KICK;
	int mod_update_rate = 8;

	Dictionary parameters;
	ModulatedParameter *params[DRUM_PARAM_COUNT] = {};
	// Set where a parameter's source is an envelope.
	const ModulationSource *envelopes[DRUM_PARAM_COUNT] = {};
	ModulatedParameter *param_seed = nullptr; // Not part of the sound.

	// Note state.
	bool sounding = false;
	bool started = false;
	bool cleared = false; // reset_realtime() dropped the hit's state.
	int64_t samples = 0; // Since the hit.
	double time_origin = 0.0;
	uint32_t hits = 0; // Each hit of a voice draws its own noise.
	uint32_t noise_state = 1;
	float velocity = 1.0f;

	double phase[OSCILLATORS] = {};
	float increment[OSCILLATORS] = {}; // Cycles per sample, without the sweep.
	// Envelopes and their factors per sample.
	float envelope = 0.0f, envelope_factor = 0.0f; // `decay`: the end of the hit.
	float body = 0.0f, body_factor = 0.0f; // A part that dies sooner.
	float click = 0.0f, click_factor = 0.0f; // The attack.
	float sweep = 0.0f, sweep_factor = 0.0f; // The pitch drop.
	Filter band_filter, high_filter, air_filter;
	float click_coefficient = 0.0f;
	float click_state = 0.0f;
	float dc_coefficient = 0.0f;
	float dc_state = 0.0f;
	float noise_scale = 1.0f; // The same noise per Hz at every sample rate.

	// Read every control period.
	Glide level, tone, snap, drive;
	float sweep_depth = 0.0f;
	float drive_gain = 0.0f; // 0: off.
	float drive_scale = 1.0f;
	bool gate_closed = false; // An envelope on amplitude is over, for good.
	float level_smoothing = 1.0f;
	// What the coefficients were last computed from: pitch, decay, tone, sweep.
	float coefficient_key[4] = {};

	float last_output = 0.0f;
	float declick = 0.0f; // Fades out what a restarted voice was still playing.
	float declick_coefficient = 0.0f;

	void apply_drive();
	bool is_enveloped(DrumParam p_index) const;
	void move(Glide &r_glide, DrumParam p_index, float p_target, bool p_first);
	float read_parameter(DrumParam p_index, const Ref<SynthNoteContext> &p_context) const;
	void clear_state();
	void strike(const Ref<SynthNoteContext> &p_context);
	void update_controls(const Ref<SynthNoteContext> &p_context, float p_note, bool p_fast_pitch, bool p_first);
	void compute_coefficients(float p_semitones, float p_decay, float p_sweep, bool p_fast_pitch);
	void finish_note(SynthNoteContext *p_context);
	float next_noise();
	float square(int p_index);
	float sine(int p_index, float p_bend);
	float driven(float p_value) const;
	float next_sample();

protected:
	static void _bind_methods();

public:
	SynthDrumEngine();
	virtual ~SynthDrumEngine();

	void set_model(Model p_model);
	Model get_model() const { return model; }
	// The note a model is tuned to.
	static float get_natural_note(Model p_model);

	void set_mod_update_rate(int p_rate) { mod_update_rate = CLAMP(p_rate, 1, 64); }
	int get_mod_update_rate() const { return mod_update_rate; }

	virtual double get_next_sample_time(const SynthNoteContext &p_context) const override {
		// Its samples are timed from the hit, and the context holds the last one's.
		const bool running = started && !p_context.get_is_note_triggered();
		return running ? time_origin + (double)samples / (double)sample_rate : p_context.get_absolute_time();
	}

	virtual void set_parameter(const String &p_name, const Ref<ModulatedParameter> &p_param) override;
	virtual Ref<ModulatedParameter> get_parameter(const String &p_name) const override;
	virtual Dictionary get_parameters() const override;

	virtual PackedFloat32Array process_block(int buffer_size, const Ref<SynthNoteContext> &context, const bool &use_fast_pitch = true) override;
	virtual void render(float *out, int frames, const Ref<SynthNoteContext> &context, bool use_fast_pitch) override;
	virtual void reset() override;
	virtual void reset_realtime() override;
	virtual void forget_output() override;
	virtual void note_start() override;
	// True while the hit rings too: a released voice must not be taken as over.
	virtual bool is_fading() const override { return sounding || declick > 1.0e-4f || declick < -1.0e-4f; }
	virtual Ref<AudioStreamGeneratorEngine> duplicate() const override;
};

} // namespace godot

VARIANT_ENUM_CAST(SynthDrumEngine::Model);

#endif // DRUM_ENGINE_H
