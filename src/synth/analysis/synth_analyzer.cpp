#include "synth_analyzer.h"
#include "../core/modulated_parameter.h"
#include "../core/synth_configuration.h"
#include "../core/synth_macros.h"
#include "../core/synth_note_context.h"
#include "../effects/effect_chain.h"
#include "../effects/synth_audio_effect.h"
#include "../drum/synth_drum_kit_configuration.h"
#include "../layers/synth_layered_configuration.h"
#include "../mod/macro/synth_macro_mod_source.h"
#include <cmath>
#include <godot_cpp/core/class_db.hpp>
#include <utility>
#include <vector>

namespace godot {

namespace {

constexpr double TWO_PI = 6.283185307179586;

// In place, radix 2; the size is a power of two.
class Fft {
	int size;
	std::vector<double> cosines;
	std::vector<double> sines;

public:
	std::vector<double> re;
	std::vector<double> im;

	explicit Fft(int p_size) :
			size(p_size), cosines(p_size / 2), sines(p_size / 2), re(p_size), im(p_size) {
		for (int i = 0; i < size / 2; i++) {
			cosines[i] = std::cos(TWO_PI * i / size);
			sines[i] = -std::sin(TWO_PI * i / size);
		}
	}

	void transform() {
		for (int i = 1, j = 0; i < size; i++) {
			int bit = size >> 1;
			for (; j & bit; bit >>= 1) {
				j ^= bit;
			}
			j ^= bit;
			if (i < j) {
				std::swap(re[i], re[j]);
				std::swap(im[i], im[j]);
			}
		}
		for (int length = 2; length <= size; length <<= 1) {
			const int half = length / 2;
			const int step = size / length;
			for (int start = 0; start < size; start += length) {
				for (int k = 0; k < half; k++) {
					const double c = cosines[k * step];
					const double s = sines[k * step];
					const int a = start + k;
					const int b = a + half;
					const double tr = re[b] * c - im[b] * s;
					const double ti = re[b] * s + im[b] * c;
					re[b] = re[a] - tr;
					im[b] = im[a] - ti;
					re[a] += tr;
					im[a] += ti;
				}
			}
		}
	}
};

std::vector<double> hann(int p_length) {
	std::vector<double> window(p_length);
	for (int i = 0; i < p_length; i++) {
		window[i] = 0.5 - 0.5 * std::cos(TWO_PI * (i + 0.5) / p_length);
	}
	return window;
}

// Adds to r_power the power of each bin of the frame at p_start, scaled so that
// a full-scale sine on a bin adds 1. Samples outside the input, NaN and infinity
// count as 0; outside ones are also left out of the scale.
void add_frame(Fft &r_fft, const std::vector<double> &p_window, const float *p_samples, int64_t p_count, int64_t p_start, std::vector<double> &r_power) {
	const int size = (int)r_fft.re.size();
	const int length = (int)p_window.size();
	double weight = 0.0;
	for (int i = 0; i < size; i++) {
		double value = 0.0;
		const int64_t at = p_start + i;
		if (i < length && at >= 0 && at < p_count) {
			weight += p_window[i];
			value = std::isfinite(p_samples[at]) ? p_samples[at] * p_window[i] : 0.0;
		}
		r_fft.re[i] = value;
		r_fft.im[i] = 0.0;
	}
	if (!(weight > 0.0)) {
		return;
	}
	r_fft.transform();
	for (int k = 0; k <= size / 2; k++) {
		// DC and Nyquist have no mirror image.
		const double scale = (k == 0 || k == size / 2 ? 1.0 : 2.0) / weight;
		r_power[k] += (r_fft.re[k] * r_fft.re[k] + r_fft.im[k] * r_fft.im[k]) * scale * scale;
	}
}

float to_db(double p_power) {
	return p_power > 1.0e-14 ? (float)(10.0 * std::log10(p_power)) : SynthAnalyzer::FLOOR_DB;
}

int fft_size_of(int p_asked) {
	int size = SynthAnalyzer::MIN_FFT;
	while (size < p_asked && size < SynthAnalyzer::MAX_FFT) {
		size <<= 1;
	}
	return size;
}

// Power per bin, averaged over half-overlapping frames of the whole input; the
// last one ends with the input. A shorter input is windowed over its own length
// and then padded with zeros.
std::vector<double> mean_power(const PackedFloat32Array &p_samples, int p_size) {
	std::vector<double> power(p_size / 2 + 1, 0.0);
	const int64_t count = p_samples.size();
	if (count == 0) {
		return power;
	}
	Fft fft(p_size);
	const std::vector<double> window = hann((int)MIN((int64_t)p_size, count));
	const int64_t last = MAX(count - p_size, (int64_t)0);
	int64_t frames = 0;
	for (int64_t start = 0;; start += p_size / 2) {
		add_frame(fft, window, p_samples.ptr(), count, MIN(start, last), power);
		frames++;
		if (start >= last) {
			break;
		}
	}
	for (double &value : power) {
		value /= (double)frames;
	}
	return power;
}

void bind_default_macros(const Ref<SynthConfiguration> &p_config, const std::shared_ptr<SynthMacroBlock> &p_block) {
	const Array values = p_config->get_parameters().values();
	for (int i = 0; i < values.size(); i++) {
		const Ref<ModulatedParameter> parameter = values[i];
		if (parameter.is_null()) {
			continue;
		}
		SynthMacroModSource *source = Object::cast_to<SynthMacroModSource>(parameter->get_mod_source().ptr());
		if (source != nullptr) {
			source->bind(p_block);
		}
	}
	synth_bind_macros(p_config->get_effect_chain(), p_block);
	synth_bind_macros(p_config->get_master_effect_chain(), p_block);
}

} // namespace

void SynthAnalyzer::_bind_methods() {
	ClassDB::bind_static_method("SynthAnalyzer", D_METHOD("get_spectrum", "samples", "fft_size"), &SynthAnalyzer::get_spectrum, DEFVAL(4096));
	ClassDB::bind_static_method("SynthAnalyzer", D_METHOD("get_spectrogram", "samples", "sample_rate", "columns", "rows", "min_hz", "max_hz", "fft_size"),
			&SynthAnalyzer::get_spectrogram, DEFVAL(30.0f), DEFVAL(16000.0f), DEFVAL(2048));
	ClassDB::bind_static_method("SynthAnalyzer", D_METHOD("get_peak_frequency", "samples", "sample_rate"), &SynthAnalyzer::get_peak_frequency);
	ClassDB::bind_static_method("SynthAnalyzer", D_METHOD("create_trace_note", "config"), &SynthAnalyzer::create_trace_note);
}

PackedFloat32Array SynthAnalyzer::get_spectrum(const PackedFloat32Array &p_samples, int p_fft_size) {
	PackedFloat32Array levels;
	ERR_FAIL_COND_V_MSG(p_fft_size <= 0, levels, "SynthAnalyzer: fft_size must be positive.");
	const int size = fft_size_of(p_fft_size);
	const std::vector<double> power = mean_power(p_samples, size);
	levels.resize(power.size());
	float *out = levels.ptrw();
	for (size_t k = 0; k < power.size(); k++) {
		out[k] = to_db(power[k]);
	}
	return levels;
}

PackedFloat32Array SynthAnalyzer::get_spectrogram(const PackedFloat32Array &p_samples, float p_sample_rate, int p_columns, int p_rows, float p_min_hz, float p_max_hz, int p_fft_size) {
	PackedFloat32Array levels;
	ERR_FAIL_COND_V_MSG(!(p_sample_rate > 0.0f) || !std::isfinite(p_sample_rate), levels, "SynthAnalyzer: sample_rate must be positive.");
	ERR_FAIL_COND_V_MSG(p_columns <= 0 || p_rows <= 0, levels, "SynthAnalyzer: columns and rows must be positive.");
	ERR_FAIL_COND_V_MSG(p_columns > MAX_COLUMNS || p_rows > MAX_ROWS || (int64_t)p_columns * p_rows > MAX_CELLS, levels, "SynthAnalyzer: too many columns or rows.");
	ERR_FAIL_COND_V_MSG(!(p_min_hz > 0.0f) || !(p_max_hz > p_min_hz) || !std::isfinite(p_max_hz), levels, "SynthAnalyzer: needs 0 < min_hz < max_hz.");
	ERR_FAIL_COND_V_MSG(p_fft_size <= 0, levels, "SynthAnalyzer: fft_size must be positive.");
	const int size = fft_size_of(p_fft_size);
	ERR_FAIL_COND_V_MSG((int64_t)p_columns * size > MAX_WORK, levels, "SynthAnalyzer: too many columns for this fft_size.");

	levels.resize((int64_t)p_columns * p_rows);
	levels.fill(FLOOR_DB);
	const int64_t count = p_samples.size();
	if (count == 0) {
		return levels;
	}
	Fft fft(size);
	const std::vector<double> window = hann(size);
	std::vector<double> power(size / 2 + 1);
	const double bins_per_hz = size / (double)p_sample_rate;
	const double ratio = (double)p_max_hz / p_min_hz;
	float *out = levels.ptrw();
	for (int column = 0; column < p_columns; column++) {
		const int64_t centre = (int64_t)((column + 0.5) * (double)count / p_columns);
		std::fill(power.begin(), power.end(), 0.0);
		add_frame(fft, window, p_samples.ptr(), count, centre - size / 2, power);
		for (int row = 0; row < p_rows; row++) {
			const double low = p_min_hz * std::pow(ratio, (double)row / p_rows) * bins_per_hz;
			const double high = p_min_hz * std::pow(ratio, (double)(row + 1) / p_rows) * bins_per_hz;
			if (low > size / 2) {
				continue; // Above half the sample rate
			}
			const int first = (int)std::ceil(low);
			const int last = (int)MIN(std::floor(high), (double)(size / 2));
			double value = 0.0;
			if (first <= last) {
				for (int k = first; k <= last; k++) {
					value = MAX(value, power[k]);
				}
			} else {
				// No bin in the row: between the two around its middle.
				const double middle = MIN(std::sqrt(low * high), (double)(size / 2));
				const int k = MIN((int)middle, size / 2 - 1);
				value = power[k] + (power[k + 1] - power[k]) * (middle - k);
			}
			out[(int64_t)row * p_columns + column] = to_db(value);
		}
	}
	return levels;
}

float SynthAnalyzer::get_peak_frequency(const PackedFloat32Array &p_samples, float p_sample_rate) {
	ERR_FAIL_COND_V_MSG(!(p_sample_rate > 0.0f) || !std::isfinite(p_sample_rate), 0.0f, "SynthAnalyzer: sample_rate must be positive.");
	int size = MIN_FFT;
	while (size < 32768 && (int64_t)size * 2 <= p_samples.size()) {
		size <<= 1;
	}
	// A constant offset is not a frequency, and in a short input the window
	// would spread it far above 0 Hz.
	double sum = 0.0;
	for (int64_t i = 0; i < p_samples.size(); i++) {
		sum += std::isfinite(p_samples[i]) ? p_samples[i] : 0.0f;
	}
	const float offset_level = p_samples.is_empty() ? 0.0f : (float)(sum / p_samples.size());
	PackedFloat32Array centred = p_samples.duplicate();
	float *values = centred.ptrw();
	for (int64_t i = 0; i < centred.size(); i++) {
		values[i] = std::isfinite(values[i]) ? values[i] - offset_level : 0.0f;
	}
	const std::vector<double> power = mean_power(centred, size);
	int best = 0;
	// Not DC or its neighbour.
	for (int k = 2; k < size / 2; k++) {
		if (power[k] > power[best] || (best == 0 && power[k] > 1.0e-14)) {
			best = k;
		}
	}
	if (best == 0) {
		return 0.0f;
	}
	// The top of a parabola through the levels around the highest bin.
	const double a = to_db(power[best - 1]);
	const double b = to_db(power[best]);
	const double c = to_db(power[best + 1]);
	const double curve = a - 2.0 * b + c;
	const double offset = curve < 0.0 ? CLAMP(0.5 * (a - c) / curve, -0.5, 0.5) : 0.0;
	return (float)((best + offset) * p_sample_rate / size);
}

Ref<SynthNoteContext> SynthAnalyzer::create_trace_note(const Ref<SynthConfiguration> &p_config) {
	ERR_FAIL_COND_V_MSG(p_config.is_null(), Ref<SynthNoteContext>(), "SynthAnalyzer: config is null.");
	const std::shared_ptr<SynthMacroBlock> block = synth_default_macros(p_config);
	bind_default_macros(p_config, block);
	const SynthLayeredConfiguration *layered = Object::cast_to<SynthLayeredConfiguration>(p_config.ptr());
	for (int i = 0; layered != nullptr && i < layered->get_layer_count(); i++) {
		const Ref<SynthLayer> layer = layered->get_layer(i);
		if (layer.is_valid() && layer->get_configuration().is_valid()) {
			bind_default_macros(layer->get_configuration(), block);
		}
	}
	const SynthDrumKitConfiguration *kit = Object::cast_to<SynthDrumKitConfiguration>(p_config.ptr());
	for (int i = 0; kit != nullptr && i < kit->get_piece_count(); i++) {
		const Ref<SynthDrumKitPiece> piece = kit->get_piece(i);
		if (piece.is_valid() && piece->get_configuration().is_valid()) {
			bind_default_macros(piece->get_configuration(), block);
		}
	}
	Ref<SynthNoteContext> note;
	note.instantiate();
	note->set_voice_id(1); // As SynthOfflineRenderer, for random sources
	return note;
}

} // namespace godot
