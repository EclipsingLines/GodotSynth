#ifndef SAMPLE_ENGINE_H
#define SAMPLE_ENGINE_H

#include "../core/audio_stream_generator_engine.h"
#include "../core/modulated_parameter.h"
#include "../core/note_ending.h"
#include "../core/synth_note_context.h"
#include "sample_data.h"
#include "sample_params.h"
#include <cstdint>
#include <memory>

namespace godot {

// Plays a recording, pitched by the note, with 4-point Hermite interpolation.
// A stereo recording makes a stereo voice.
//
// Parameters are read every mod_update_rate samples, counted from the start of
// the note, so the output does not depend on the block size. Level and pitch
// move linearly in between.
class SynthSampleEngine : public AudioStreamGeneratorEngine {
	GDCLASS(SynthSampleEngine, AudioStreamGeneratorEngine);

public:
	// The same numbers as SynthSampleConfiguration::LoopMode.
	enum LoopMode {
		LOOP_FROM_FILE,
		LOOP_OFF,
		LOOP_FORWARD,
		LOOP_PINGPONG,
	};

	// What a note plays. Copied from the configuration.
	struct Settings {
		std::shared_ptr<const SampleData> data; // Null: silence.
		int root_note = 60;
		LoopMode loop_mode = LOOP_FROM_FILE;
		int loop_begin = 0;
		int loop_end = 0; // 0 or less: the end of the file.
		bool reverse = false;
		bool one_shot = false;
		bool granular = false;
		// Of the file, as it is when the engine is made.
		double file_rate = 44100.0;
		// Of the file, for LOOP_FROM_FILE.
		AudioStreamWAV::LoopMode file_loop = AudioStreamWAV::LOOP_DISABLED;
		int file_loop_begin = 0;
		int file_loop_end = 0;
	};

private:
	// How the frames of a recording follow each other, in the direction it is
	// played. Frames count on without end; frame() says which one is heard.
	struct Loop {
		enum Kind {
			NONE,
			FORWARD, // The `length` frames that end at `last`, again and again.
			PINGPONG, // Between `last - length` and `last`.
			MIRROR, // The `length` frames that end at `last`, back and forth, the ends twice.
			BACKWARD, // Backwards from `last`, `length` frames, again and again.
		};
		Kind kind = NONE;
		int last = 0;
		int length = 0;
	};

	Settings settings;
	Loop loop;
	Dictionary parameters;
	ModulatedParameter *params[SAMPLE_PARAM_COUNT] = {};
	ModulatedParameter *param_seed = nullptr; // Not part of the sound.
	int mod_update_rate = 8;

	NoteEnding ending;
	// A one-shot's parameters see this instead of the note: never released.
	Ref<SynthNoteContext> held;
	bool start_zero_wanted = false; // The first frame played is not zero.
	bool end_fade_wanted = false; // The last one is not.
	uint32_t notes = 0;
	double position = 0.0; // In frames, counting on through loops.
	double step = 0.0, step_change = 0.0; // Frames a sample.
	float level = 0.0f, level_step = 0.0f;
	int64_t samples = 0; // Since the note started.
	int fade_in = 0; // Samples, 0 for none.
	int counter = 0; // Samples to the next control update.
	bool was_note_on = false;
	bool fresh = true; // No control update in this note yet.
	bool sounding = false; // The note is running: false once it is over.
	float last_bases[SAMPLE_PARAM_COUNT] = {};

	// The fade of a note this engine was taken from, rendered ahead and added to
	// what comes next, before the effects. Ring buffers.
	static constexpr int FADE_CAPACITY = 1024;
	float fade_left[FADE_CAPACITY] = {};
	float fade_right[FADE_CAPACITY] = {};
	int fade_start = 0;
	int fade_frames = 0;

	// --- Granular playback (sample_grains.cpp) ---------------------------------

	struct Grain {
		double position = 0.0; // In frames, as the playhead counts them.
		double rate = 1.0; // Of this grain against the note's step: pitch_spray.
		// A grain lined up with the one before carries the same wave a whole
		// number of periods away: position - shift is where it counts as reading.
		double shift = 0.0;
		float left = 1.0f, right = 1.0f; // Its pan.
		int age = 0; // Samples.
		int length = 0; // 0: not playing.
		float fade = 1.0f; // Samples of the window's rise, and of its fall.
	};

	// Sized for the largest overlap with its jitter, and for grains of a longer
	// size that still sound beside shorter ones. A grain too many is left out.
	static constexpr int GRAINS = 24;
	Grain grains[GRAINS];
	uint32_t random_state = 1;
	double next_grain = 0.0; // Samples to the next grain's start.
	// Where the last grain reads now, to line the next one up with it.
	double lead = 0.0, lead_shift = 0.0;
	bool has_lead = false;
	// Whether grain_spread makes this engine's mono file stereo. Decided as the
	// parameter is set, so that it stays what it was while the engine plays.
	bool wide = false;
	double head_step = 0.0, head_step_change = 0.0; // Of the playhead, frames a sample.
	bool head_waits = false; // A modulated speed has run into an end of the file.
	float exit_level = 1.0f; // Falls to 0 once the playhead has left the file.
	// A one_shot whose note-off has been ignored and that then stopped moving:
	// it is faded out. Samples left and in all, 0 while not.
	int stop_left = 0, stop_length = 0;
	bool note_off_ignored = false;
	// The level correction for grains that are not copies of each other.
	float spread_gain = 1.0f, spread_gain_step = 0.0f;
	int gain_counter = 0;
	// What the next grain starts with, read with the other parameters.
	float grain_position = 0.0f;
	float grain_seconds = 0.08f;
	float overlap = 4.0f;
	float spray = 0.0f;
	float pitch_spray = 0.0f;
	float spread = 0.0f;

	static void build_window();
	bool speed_is_modulated() const;
	// The speed where no modulation moves it.
	float fixed_speed() const;
	// Whether the playhead is sure to get to an end of the file.
	bool plays_once() const;
	void start_grains(uint32_t p_seed);
	double loop_low() const;
	double loop_period() const;
	// In samples, for a grain that reads p_pace frames a sample.
	double grain_length(double p_pace) const;
	void spawn_grain(int p_age, bool p_at_playhead);
	// The place near p_place whose wave goes on as the last grain's does, from
	// 0 to p_highest. p_length: the grain's, in samples.
	double line_up(double p_place, double p_length, double p_highest, bool &r_alike) const;
	// The frame of the file heard as the p_frame-th.
	int64_t file_frame(int64_t p_frame) const;
	float window(const Grain &p_grain) const;
	float grain_read(const float *p_data, double p_position) const;
	float coherence_gain() const;
	bool next_grains(float &r_left, float &r_right);

	void set_up_loop();
	int frame(int64_t p_frame) const;
	float read(const float *p_data, int64_t p_frame, float p_t) const;
	float read_parameter(SampleParam p_index, const Ref<SynthNoteContext> &p_context) const;
	const Ref<SynthNoteContext> &seen_by_parameters(const Ref<SynthNoteContext> &p_context);
	void start_note(SynthNoteContext *p_context);
	void update_controls(const Ref<SynthNoteContext> &p_context);
	// The next sample of the recording. False once it is over.
	bool next_frame(float &r_left, float &r_right);
	void next_fade_frame(float &r_left, float &r_right);
	void render_sides(float *left, float *right, int frames, const Ref<SynthNoteContext> &context);

protected:
	static void _bind_methods();

public:
	SynthSampleEngine();
	virtual ~SynthSampleEngine();

	// Main thread, before the engine plays.
	void set_settings(const Settings &p_settings);

	void set_mod_update_rate(int p_rate) { mod_update_rate = CLAMP(p_rate, 1, 64); }
	int get_mod_update_rate() const { return mod_update_rate; }

	virtual void set_parameter(const String &p_name, const Ref<ModulatedParameter> &p_param) override;
	virtual Ref<ModulatedParameter> get_parameter(const String &p_name) const override;
	virtual Dictionary get_parameters() const override;

	virtual PackedFloat32Array process_block(int buffer_size, const Ref<SynthNoteContext> &context, const bool &use_fast_pitch = true) override;
	virtual void render(float *out, int frames, const Ref<SynthNoteContext> &context, bool use_fast_pitch) override;
	// A granular mono file is stereo only when grain_spread can move its grains.
	virtual bool is_stereo() const override;
	virtual void render_stereo(float *left, float *right, int frames, const Ref<SynthNoteContext> &context, bool use_fast_pitch) override;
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

#endif // SAMPLE_ENGINE_H
