#ifndef RESONATOR_ENGINE_H
#define RESONATOR_ENGINE_H

#include "../core/audio_stream_generator_engine.h"
#include "../core/modulated_parameter.h"
#include "../mod/adsr/adsr.h"
#include "resonator_exciter.h"
#include "resonator_materials.h"
#include "resonator_params.h"

namespace godot {

// Physical modelling voice: a plucked string (extended Karplus-Strong) or a
// struck object (a bank of two-pole resonators). A note ends by itself when the
// string or object has rung out; an amplitude envelope is optional.
//
// Coefficients are updated every mod_update_rate samples, counted from the start
// of the note, so the output does not depend on the block size.
class ResonatorEngine : public AudioStreamGeneratorEngine {
	GDCLASS(ResonatorEngine, AudioStreamGeneratorEngine);

public:
	double get_next_sample_time(const SynthNoteContext &p_context) const override {
		// Its samples are timed from the excitation, and the context holds the last one's.
		const bool running = started && !p_context.get_is_note_triggered();
		return running ? time_origin + (double)samples / (double)sample_rate : p_context.get_absolute_time();
	}
	enum Mode {
		MODE_STRING,
		MODE_MODAL
	};

	static constexpr int LINE_SIZE = 8192; // Power of two.

private:
	static constexpr int LINE_MASK = LINE_SIZE - 1;
	static constexpr int ALLPASS_SECTIONS = 4;

	// A value that follows its target smoothly: a one-pole step per control
	// period, interpolated linearly inside it.
	struct Smoothed {
		float value = 0.0f;
		float goal = 0.0f;
		float step = 0.0f;
		void snap(float p_value) {
			value = goal = p_value;
			step = 0.0f;
		}
		void aim(float p_target, float p_coefficient, float p_inv_period) {
			value = goal;
			goal += p_coefficient * (p_target - goal);
			step = (goal - value) * p_inv_period;
		}
		// Caps the change per sample after aim().
		void limit_step(float p_largest, float p_period) {
			if (step > p_largest || step < -p_largest) {
				step = step > 0.0f ? p_largest : -p_largest;
				goal = value + step * p_period;
			}
		}
		float next() {
			const float out = value;
			value += step;
			return out;
		}
	};

	Mode mode = MODE_STRING;
	int mod_update_rate = 8;

	Dictionary parameters;
	ModulatedParameter *params[RESONATOR_PARAM_COUNT] = {};
	// Set when `amplitude` is an envelope that falls to silence by itself.
	Ref<ADSR> amplitude_envelope;

	// Note state.
	bool sounding = false; // Excited and not yet rung out.
	bool started = false; // Excited at least once since note_start().
	bool releasing = false;
	int64_t samples = 0; // Since the excitation.
	double time_origin = 0.0;
	float frequency = 440.0f;
	bool cleared = false; // reset_realtime() dropped the note's state.
	float last_output = 0.0f;
	float declick = 0.0f; // Fades out what a restarted voice was still playing.
	float declick_coefficient = 0.0f;
	float smoothing = 1.0f;
	Smoothed amplitude;
	ResonatorExciter exciter;

	// String mode.
	float line[LINE_SIZE] = {};
	float scratch[LINE_SIZE] = {};
	int write_index = 0;
	Smoothed delay;
	Smoothed loop_gain;
	Smoothed damping_pole;
	Smoothed allpass_k;
	Smoothed allpass_c;
	// The DC shelf: its pole is 1 - dc_coefficient, its gain at 0 Hz 1 - dc_depth.
	Smoothed dc_coefficient;
	Smoothed dc_depth;
	float dc_input = 0.0f;
	float dc_output = 0.0f;
	float damping_state = 0.0f;
	float allpass_state[ALLPASS_SECTIONS] = {};
	// What the string's coefficients were last computed from: frequency, decay,
	// damping, stiffness and release (0 while held); and the values they head for.
	float string_key[5] = {};
	float string_target[7] = {};
	float peak = 0.0f;
	int window_position = 0;
	int window_length = 64;

	// Modal mode: each resonator is a decaying rotation (cos, sin) of a pair.
	float mode_x[RESONATOR_MODES] = {};
	float mode_y[RESONATOR_MODES] = {};
	float mode_cos[RESONATOR_MODES] = {};
	float mode_sin[RESONATOR_MODES] = {};
	float mode_input[RESONATOR_MODES] = {}; // 0 for modes too close to Nyquist.
	float mode_weight[RESONATOR_MODES] = {};
	float mode_weight_goal[RESONATOR_MODES] = {};
	float mode_weight_step[RESONATOR_MODES] = {};
	float mode_weight_target[RESONATOR_MODES] = {};
	// What the coefficients were last computed from: frequency, decay, damping,
	// material, strike position and release (0 while held).
	float mode_key[6] = {};

	float read_parameter(ResonatorParam p_index, const Ref<SynthNoteContext> &p_context) const;
	void clear_state();
	void excite(const Ref<SynthNoteContext> &p_context);
	void update_string(const Ref<SynthNoteContext> &p_context, bool p_snap);
	void aim_string();
	void update_modes(const Ref<SynthNoteContext> &p_context, bool p_snap);
	void compute_modes(const float *p_key);
	bool flush_modes();
	void fill_string(const Ref<SynthNoteContext> &p_context);
	float filter_loop(float p_value, float p_pole, float p_k, float p_c, float p_dc, float p_depth);
	float next_string_sample();
	float next_modal_sample();
	void finish_note(SynthNoteContext *p_context);

protected:
	static void _bind_methods();

public:
	ResonatorEngine();
	virtual ~ResonatorEngine();

	void set_mode(Mode p_mode);
	Mode get_mode() const { return mode; }

	void set_mod_update_rate(int p_rate) { mod_update_rate = CLAMP(p_rate, 1, 64); }
	int get_mod_update_rate() const { return mod_update_rate; }

	// Resonators of modal mode that still hold a signal.
	int get_ringing_modes() const;

	virtual void set_parameter(const String &p_name, const Ref<ModulatedParameter> &p_param) override;
	virtual Ref<ModulatedParameter> get_parameter(const String &p_name) const override;
	virtual Dictionary get_parameters() const override;

	virtual PackedFloat32Array process_block(int buffer_size, const Ref<SynthNoteContext> &context, const bool &use_fast_pitch = true) override;
	virtual void render(float *out, int frames, const Ref<SynthNoteContext> &context, bool use_fast_pitch) override;
	virtual void reset() override;
	virtual void reset_realtime() override;
	virtual void forget_output() override;
	virtual void note_start() override;
	// A restarted voice lets its last sample die away (see `declick`).
	virtual bool is_fading() const override { return declick > 1.0e-4f || declick < -1.0e-4f; }
	virtual Ref<AudioStreamGeneratorEngine> duplicate() const override;
};

} // namespace godot

VARIANT_ENUM_CAST(ResonatorEngine::Mode);

#endif // RESONATOR_ENGINE_H
