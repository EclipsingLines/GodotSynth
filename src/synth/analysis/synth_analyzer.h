#ifndef SYNTH_ANALYZER_H
#define SYNTH_ANALYZER_H

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>

namespace godot {

class SynthConfiguration;
class SynthNoteContext;

// What a rendered sound looks like: spectrum, spectrogram and peak frequency of
// a block of samples. Static and without shared state, so usable on any thread.
// Not for the audio thread: it allocates.
class SynthAnalyzer : public RefCounted {
	GDCLASS(SynthAnalyzer, RefCounted)

protected:
	static void _bind_methods();

public:
	static constexpr float FLOOR_DB = -140.0f;
	static constexpr int MIN_FFT = 64;
	static constexpr int MAX_FFT = 65536;
	static constexpr int MAX_COLUMNS = 4096;
	static constexpr int MAX_ROWS = 1024;
	static constexpr int64_t MAX_CELLS = 1 << 20;
	// Samples all columns of a spectrogram may transform together.
	static constexpr int64_t MAX_WORK = 1 << 24;

	static PackedFloat32Array get_spectrum(const PackedFloat32Array &p_samples, int p_fft_size = 4096);
	static PackedFloat32Array get_spectrogram(const PackedFloat32Array &p_samples, float p_sample_rate, int p_columns, int p_rows, float p_min_hz = 30.0f, float p_max_hz = 16000.0f, int p_fft_size = 2048);
	static float get_peak_frequency(const PackedFloat32Array &p_samples, float p_sample_rate);

	// Main thread: a note to read the modulation of p_config with, as a render
	// would. Binds the macro sources of p_config to their defaults, so pass a copy.
	static Ref<SynthNoteContext> create_trace_note(const Ref<SynthConfiguration> &p_config);
};

} // namespace godot

#endif // SYNTH_ANALYZER_H
