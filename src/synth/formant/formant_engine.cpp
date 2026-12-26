#include "formant_engine.h"
#include "../core/output_stage.h"
#include "../effects/effect_chain.h"
#include <algorithm>
#include <cmath>
#include <godot_cpp/core/class_db.hpp>
#include <vector>

namespace godot {

namespace {

constexpr float PI_F = 3.14159265358979f;
constexpr float TAU_F = 6.28318530717959f;

// A tenor's five formants for a, e, i, o, u: Hertz, bandwidth in Hertz and
// level in dB (the widely published table of sung vowels, with the second
// formant of "u" raised from -20 dB, which hid it under the first one).
constexpr float FORMANT_HERTZ[SynthFormantEngine::VOWELS][SynthFormantEngine::FORMANTS] = {
	{ 650.0f, 1080.0f, 2650.0f, 2900.0f, 3250.0f },
	{ 400.0f, 1700.0f, 2600.0f, 3200.0f, 3580.0f },
	{ 290.0f, 1870.0f, 2800.0f, 3250.0f, 3540.0f },
	{ 400.0f, 800.0f, 2600.0f, 2800.0f, 3000.0f },
	{ 350.0f, 600.0f, 2700.0f, 2900.0f, 3300.0f },
};
constexpr float FORMANT_WIDTH[SynthFormantEngine::VOWELS][SynthFormantEngine::FORMANTS] = {
	{ 80.0f, 90.0f, 120.0f, 130.0f, 140.0f },
	{ 70.0f, 80.0f, 100.0f, 120.0f, 120.0f },
	{ 40.0f, 90.0f, 100.0f, 120.0f, 120.0f },
	{ 40.0f, 80.0f, 100.0f, 120.0f, 120.0f },
	{ 40.0f, 60.0f, 100.0f, 120.0f, 120.0f },
};
constexpr float FORMANT_DB[SynthFormantEngine::VOWELS][SynthFormantEngine::FORMANTS] = {
	{ 0.0f, -6.0f, -7.0f, -8.0f, -22.0f },
	{ 0.0f, -14.0f, -12.0f, -14.0f, -20.0f },
	{ 0.0f, -15.0f, -18.0f, -20.0f, -30.0f },
	{ 0.0f, -10.0f, -12.0f, -12.0f, -26.0f },
	{ 0.0f, -12.0f, -17.0f, -14.0f, -26.0f },
};

constexpr float LOUDNESS = 0.16f; // RMS of a held voice at amplitude and velocity 1.
constexpr float WHISPER = 0.6f; // Breath alone against the voice.
constexpr float FORMANT_APART = 0.25f; // How far a pushed formant stays above the one below.
constexpr float NOISE_CORNER = 800.0f; // Above it the noise falls like the voice.
constexpr float SMOOTH_SECONDS = 0.005f;
constexpr float THROAT_SECONDS = 0.02f; // Vowel and size: slower, so that a jump does not burst.
constexpr float RISE_SECONDS = 0.01f; // The level correction on its way up.
constexpr float MOUTH_SECONDS = 0.004f; // Mouth, nose and hiss: a "b" opens in 12 ms.
constexpr float LIPS_HERTZ = 220.0f; // The first formant behind closed lips, on an adult.
constexpr float HUM_HERTZ = 270.0f; // And with the nose open.
constexpr float LIPS_LEVEL = 0.1f; // A closed mouth against an open one.
constexpr float HUM_LEVEL = 0.5f;
constexpr float HISS_Q = 2.5f;
constexpr float SH_HERTZ = 2700.0f;
constexpr float S_HERTZ = 6500.0f;
constexpr float F_HERTZ = 9000.0f; // "f" and "h" are flat up to here.
constexpr int HISS_POINTS = 128; // Frequencies the hiss's level is measured at.
constexpr float START_SECONDS = 0.002f;
constexpr float STEAL_FADE_SECONDS = 0.003f;
constexpr float VIBRATO_HERTZ = 5.5f;
constexpr float VIBRATO_DELAY = 0.3f;
constexpr float DETUNE_SEMITONES[SynthFormantEngine::MAX_SINGERS] = { 0.0f, 0.11f, -0.10f, 0.06f, -0.15f, 0.16f };

// The most harmonics the loudness correction adds up one by one. It reaches
// past the upper formants for notes from about 90 Hz up.
constexpr int NORM_HARMONICS = 128;
constexpr float MOST_NORM = 1000.0f;

// One period of a sawtooth of sines, amplitude 1 / harmonic, with a limited
// number of harmonics. The glottal pulse's derivative, before the tilt.
struct Tables {
	static constexpr int SIZE = 4096;
	static constexpr int LEVELS = 24;
	static constexpr int HARMONICS[LEVELS] = { 1, 2, 3, 4, 5, 6, 8, 10, 12, 16, 20, 24, 32, 40, 48, 64, 80, 96, 128, 160, 192, 256, 384, 512 };
	std::vector<float> data;

	Tables() {
		data.assign((SIZE + 1) * LEVELS, 0.0f);
		std::vector<float> sine(SIZE);
		for (int i = 0; i < SIZE; i++) {
			sine[i] = (float)std::sin(2.0 * 3.14159265358979323846 * i / SIZE);
		}
		std::vector<float> sum(SIZE, 0.0f);
		int harmonic = 1;
		for (int level = 0; level < LEVELS; level++) {
			for (; harmonic <= HARMONICS[level]; harmonic++) {
				for (int i = 0; i < SIZE; i++) {
					sum[i] += sine[(harmonic * i) % SIZE] / (float)harmonic;
				}
			}
			float *out = &data[(SIZE + 1) * level];
			std::copy(sum.begin(), sum.end(), out);
			out[SIZE] = out[0];
		}
	}

	// The level with the most harmonics that are at most p_wanted.
	static int level_for(float p_wanted) {
		int level = 0;
		while (level + 1 < LEVELS && (float)HARMONICS[level + 1] <= p_wanted) {
			level++;
		}
		return level;
	}

	const float *get(int p_level) const {
		return &data[(SIZE + 1) * p_level];
	}
};

// Built on the first use, which is the main thread's: an engine's constructor.
const Tables &tables() {
	static const Tables made;
	return made;
}

float read_table(const float *p_table, double p_phase) {
	const float at = (float)p_phase * Tables::SIZE;
	const int i = MIN((int)at, Tables::SIZE - 1);
	return p_table[i] + (at - (float)i) * (p_table[i + 1] - p_table[i]);
}

float next_random(uint32_t &r_state) {
	r_state ^= r_state << 13;
	r_state ^= r_state >> 17;
	r_state ^= r_state << 5;
	return (float)(r_state >> 8) * (1.0f / 16777216.0f);
}

uint32_t mix_bits(uint32_t p_value) {
	p_value = (p_value ^ (p_value >> 16)) * 0x85ebca6bu;
	p_value = (p_value ^ (p_value >> 13)) * 0xc2b2ae35u;
	p_value ^= p_value >> 16;
	return p_value != 0 ? p_value : 1u;
}

// sin(2 pi p), and p kept in 0..1.
float advance_sine(float &r_phase, float p_cycles) {
	r_phase += p_cycles;
	r_phase -= std::floor(r_phase);
	return std::sin(TAU_F * r_phase);
}

// A one-pole low-pass (trapezoidal): its coefficient.
float low_pass_coefficient(float p_hertz, float p_rate) {
	const float g = std::tan(PI_F * MIN(p_hertz, 0.45f * p_rate) / p_rate);
	return g / (1.0f + g);
}

float tilt_hertz(float p_tension) {
	return 350.0f * std::pow(18.0f, p_tension);
}

// What takes back the source's fall at p_hertz, so that the table's levels are heard.
float source_fall(float p_hertz) {
	const float tilt = p_hertz / tilt_hertz(0.5f);
	return (p_hertz / 500.0f) * std::sqrt(1.0f + tilt * tilt);
}

// tan(w / 2) at HISS_POINTS frequencies up to half the sample rate.
struct HissPoints {
	float tangent[HISS_POINTS];

	HissPoints() {
		for (int i = 0; i < HISS_POINTS; i++) {
			tangent[i] = std::tan(0.5f * PI_F * ((float)i + 0.5f) / (float)HISS_POINTS);
		}
	}
};

// Built like the tables, on the main thread.
const HissPoints &hiss_points() {
	static const HissPoints made;
	return made;
}

// Towards p_target, and there once it is close.
void follow(float &r_value, float p_target, float p_share) {
	r_value += p_share * (p_target - r_value);
	if (std::fabs(p_target - r_value) < 1.0e-4f) {
		r_value = p_target;
	}
}

} // namespace

void SynthFormantEngine::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_singers", "count"), &SynthFormantEngine::set_singers);
	ClassDB::bind_method(D_METHOD("get_singers"), &SynthFormantEngine::get_singers);
	ClassDB::bind_method(D_METHOD("set_mod_update_rate", "rate"), &SynthFormantEngine::set_mod_update_rate);
	ClassDB::bind_method(D_METHOD("get_mod_update_rate"), &SynthFormantEngine::get_mod_update_rate);
	ClassDB::bind_method(D_METHOD("set_parameter", "name", "param"), &SynthFormantEngine::set_parameter);
	ClassDB::bind_method(D_METHOD("get_parameter", "name"), &SynthFormantEngine::get_parameter);
	ClassDB::bind_method(D_METHOD("get_parameters"), &SynthFormantEngine::get_parameters);
	// Resource.duplicate() copies properties only; this is the engine's own copy.
	ClassDB::bind_method(D_METHOD("clone"), &SynthFormantEngine::duplicate);
}

SynthFormantEngine::SynthFormantEngine() {
	table = tables().get(0);
	hiss_points();
}

SynthFormantEngine::~SynthFormantEngine() {
}

void SynthFormantEngine::set_parameter(const String &p_name, const Ref<ModulatedParameter> &p_param) {
	parameters[p_name] = p_param;
	refresh_note_start_params(parameters);
	if (p_name == "seed") {
		param_seed = p_param.ptr();
	}
	for (int i = 0; i < FORMANT_PARAM_COUNT; i++) {
		if (p_name == FORMANT_PARAMS[i].name) {
			params[i] = p_param.is_valid() ? p_param.ptr() : nullptr;
		}
	}
}

Ref<ModulatedParameter> SynthFormantEngine::get_parameter(const String &p_name) const {
	if (parameters.has(p_name)) {
		return parameters[p_name];
	}
	return Ref<ModulatedParameter>();
}

Dictionary SynthFormantEngine::get_parameters() const {
	return parameters;
}

float SynthFormantEngine::read_parameter(FormantParam p_index, const Ref<SynthNoteContext> &p_context) const {
	const FormantParamInfo &info = FORMANT_PARAMS[p_index];
	const float value = params[p_index] ? params[p_index]->get_value(p_context) : info.def;
	if (OutputStage::is_non_finite(value)) {
		// A broken amplitude is silence, a broken anything else its default.
		return p_index == FORMANT_AMPLITUDE ? 0.0f : info.def;
	}
	return CLAMP(value, info.min, info.max);
}

bool SynthFormantEngine::is_moved(FormantParam p_index) const {
	const ModulatedParameter *param = params[p_index];
	return param && (param->get_mod_source_ptr() || param->get_base_value() != FORMANT_PARAMS[p_index].def);
}

void SynthFormantEngine::clear_state() {
	for (Resonator &resonator : bank) {
		resonator.s1 = resonator.s2 = 0.0f;
	}
	tilt_state = air_state = 0.0f;
	noise_low = 0.0f;
	level = level_step = 0.0f;
	hiss_bands[0] = hiss_bands[1] = HissBand();
	hiss_low = 0.0f;
	hiss_gain = hiss_step = 0.0f;
	colored = false;
}

void SynthFormantEngine::start_note(SynthNoteContext *p_context) {
	// What still sounds dies away by itself; the new note starts from rest.
	fade_out_note();
	clear_state();
	ending.reset();
	samples = 0;
	updated_at = 0;
	counter = 0;
	was_note_on = false;
	fresh = true;
	sounding = true;
	norm_age = 0;

	// A "seed" control repeats a note, whatever voice plays it. Without one the
	// same voice and note number give the same noise, so offline renders repeat.
	const float wanted = param_seed ? param_seed->get_base_value() : 0.0f;
	const bool seeded = wanted >= 1.0f;
	const uint64_t id = (uint64_t)(p_context->value_id != 0 ? p_context->value_id : p_context->get_voice_id());
	noise_state = mix_bits(seeded
					? (uint32_t)MIN(wanted, 16777215.0f) + 0x9e3779b9u
					: ((uint32_t)id * 2654435761u) ^ ((uint32_t)(id >> 32) * 2246822519u) ^ (notes * 40503u + 0x9e3779b9u));
	notes++;
	hiss_state = mix_bits(noise_state ^ 0xbb67ae85u);
	p_context->note_seed = seeded ? noise_state : 0u;
	if (seeded && fade_frames == 0 && effect_chain.is_valid()) {
		effect_chain.ptr()->reset_for_seed();
	}

	uint32_t state = mix_bits(noise_state ^ 0x6a09e667u);
	for (int i = 0; i < MAX_SINGERS; i++) {
		Singer &singer = voices[i];
		singer = Singer();
		// Quadratic phases (a Gauss sum): the fundamentals add up as unrelated
		// ones do, neither to a peak nor to a hole.
		singer.phase = (double)((i * i) % MAX(singers, 1)) / (double)MAX(singers, 1) + 0.25 * i / MAX_SINGERS;
		singer.phase -= std::floor(singer.phase);
		singer.detune = singers > 1 ? DETUNE_SEMITONES[i] + 0.04f * (next_random(state) - 0.5f) : 0.0f;
		singer.drift_phase = next_random(state);
		singer.drift_rate = 0.3f + 0.6f * next_random(state);
		singer.vibrato_phase = next_random(state);
		singer.vibrato_rate = VIBRATO_HERTZ * (0.94f + 0.12f * next_random(state));
		singer.wander_phase = next_random(state);
		singer.onset = i == 0 ? 0.0f : 0.04f * next_random(state);
		singer.growl_state = mix_bits(state ^ (uint32_t)(i + 1));
	}
}

// The five formants for `vowel`, blended in log frequency, on a throat of p_size.
void SynthFormantEngine::update_formants(float p_size) {
	const int from = CLAMP((int)vowel, 0, VOWELS - 2);
	const float t = CLAMP(vowel - (float)from, 0.0f, 1.0f);
	for (int i = 0; i < FORMANTS; i++) {
		const float low = FORMANT_HERTZ[from][i];
		table_hertz[i] = low * std::pow(FORMANT_HERTZ[from + 1][i] / low, t) / p_size;
		formant_width[i] = (FORMANT_WIDTH[from][i] + t * (FORMANT_WIDTH[from + 1][i] - FORMANT_WIDTH[from][i])) / p_size;
		const float db = FORMANT_DB[from][i] + t * (FORMANT_DB[from + 1][i] - FORMANT_DB[from][i]);
		table_level[i] = std::pow(10.0f, db / 20.0f);
	}
}

// p_first is where the first formant is: the table's place, or the note where
// that is higher, as a soprano opens the mouth. The others stay above it. With
// a harmonic right on the first formant the five cannot cancel each other. Else
// a high note can fall where they almost do: the level correction would have to
// be huge there, and whatever moved would set the other formants ringing far
// louder than the note.
void SynthFormantEngine::tune_formants(float p_first) {
	const float nyquist_limit = 0.45f * sample_rate;
	for (int i = 0; i < FORMANTS; i++) {
		const float hertz = MAX(table_hertz[i], p_first * (1.0f + FORMANT_APART * (float)i));
		// A formant near the top of the band fades out.
		const float heard = i == 0 ? 1.0f : CLAMP((nyquist_limit - hertz) / (0.08f * sample_rate), 0.0f, 1.0f);
		formant_hertz[i] = MIN(hertz, nyquist_limit);
		// The source falls by 6 dB an octave, and more above the tilt of a
		// middle tension: taken back, so that the table's levels are heard.
		// Multiplied in this order: the sound depends on the rounding.
		const float tilt = formant_hertz[i] / tilt_hertz(0.5f);
		formant_level[i] = table_level[i] * heard * (formant_hertz[i] / 500.0f) * std::sqrt(1.0f + tilt * tilt);
	}
}

void SynthFormantEngine::shape_formant(int p_index, float p_note_hertz, float &r_hertz, float &r_width, float &r_level) const {
	if (p_index == 0) {
		// The first formant falls as the mouth closes, never below the note.
		const float closed = (LIPS_HERTZ + (HUM_HERTZ - LIPS_HERTZ) * nasal) / size;
		if (mouth < 1.0f && r_hertz > closed) {
			const float hertz = MIN(MAX(closed * std::pow(r_hertz / closed, mouth), p_note_hertz), r_hertz);
			r_level *= source_fall(hertz) / source_fall(r_hertz);
			r_hertz = hertz;
		}
		r_width *= 1.0f + nasal;
		return;
	}
	// The others get quieter behind the lips, and damped and wide in the nose.
	const float behind = 0.04f + 0.1f * nasal;
	r_level *= (behind + (1.0f - behind) * mouth * mouth) * (1.0f - 0.5f * nasal);
	r_width *= 1.0f + 2.0f * nasal;
}

// The hiss's filter for hiss_tone on a throat of this size, and the gain that
// makes hiss 1 as loud as breath 1 ("f" and "h" half that).
void SynthFormantEngine::tune_hiss() {
	const float nyquist_limit = 0.45f * sample_rate;
	const float sharp = CLAMP(2.0f * hiss_tone - 1.0f, 0.0f, 1.0f);
	const float centre = MIN(SH_HERTZ * std::pow(S_HERTZ / SH_HERTZ, sharp) * std::pow(size, -0.35f), 0.9f * nyquist_limit);
	const float g = std::tan(PI_F * centre / sample_rate);
	const float k = 1.0f / HISS_Q;
	hiss_a1 = 1.0f / (1.0f + g * (g + k));
	hiss_a2 = g * hiss_a1;
	hiss_a3 = g * hiss_a2;
	hiss_band_weight = MIN(2.0f * hiss_tone, 1.0f);
	hiss_low_coefficient = low_pass_coefficient(F_HERTZ, sample_rate);
	const float corner = std::tan(PI_F * MIN(F_HERTZ, nyquist_limit) / sample_rate);

	// The mean power gain up to half the sample rate, of the mix as next_hiss()
	// makes it. In w = tan(f pi / rate) both filters are the analog ones.
	const HissPoints &points = hiss_points();
	float power = 0.0f;
	for (int i = 0; i < HISS_POINTS; i++) {
		// The band-pass, twice: (i k x / (1 - x^2 + i k x))^2.
		const float x = points.tangent[i] / g;
		const float re = 1.0f - x * x, im = k * x;
		const float d = re * re + im * im;
		const float band_re = im * im / d, band_im = im * re / d;
		const float y = points.tangent[i] / corner;
		const float flat = (1.0f - hiss_band_weight) / (1.0f + y * y);
		const float sum_re = flat + hiss_band_weight * (band_re * band_re - band_im * band_im);
		const float sum_im = -flat * y + hiss_band_weight * 2.0f * band_re * band_im;
		power += sum_re * sum_re + sum_im * sum_im;
	}
	power /= (float)HISS_POINTS;
	// Uniform noise in -1..1 has a variance of 1/3, here per Hertz as at 44.1 kHz.
	const float target = WHISPER * LOUDNESS * (0.5f + 0.5f * hiss_band_weight);
	hiss_norm = target / std::sqrt(MAX(power / 3.0f, 1.0e-12f));
}

void SynthFormantEngine::update_mouth(float p_inv_period) {
	float mouth_target = 1.0f;
	if (mouth < 1.0f || nasal > 0.0f) {
		const float closed_level = LIPS_LEVEL + (HUM_LEVEL - LIPS_LEVEL) * nasal;
		mouth_target = (closed_level + (1.0f - closed_level) * mouth * mouth) * shape_ratio;
	}
	if (fresh || std::fabs(mouth_target - mouth_gain) < 1.0e-5f) {
		mouth_gain = mouth_target;
		mouth_step = 0.0f;
	} else {
		mouth_step = (mouth_target - mouth_gain) * p_inv_period;
	}

	// The hiss's filter costs a little to set, so it follows in small steps.
	if (hiss > 0.0f && (std::fabs(hiss_tone - hiss_key[0]) > 0.005f || std::fabs(size - hiss_key[1]) > 0.01f * size || sample_rate != hiss_key[2])) {
		hiss_key[0] = hiss_tone;
		hiss_key[1] = size;
		hiss_key[2] = sample_rate;
		tune_hiss();
	}
	const float hiss_target = hiss * hiss_norm;
	if (fresh || (hiss == 0.0f && std::fabs(hiss_gain) < 1.0e-6f)) {
		hiss_gain = hiss_target;
		hiss_step = 0.0f;
	} else {
		hiss_step = (hiss_target - hiss_gain) * p_inv_period;
	}
	colored = mouth_gain != 1.0f || mouth_step != 0.0f || hiss_gain != 0.0f || hiss_step != 0.0f;
}

float SynthFormantEngine::next_hiss() {
	const float white = 2.0f * next_random(hiss_state) - 1.0f;
	const float step = (white - hiss_low) * hiss_low_coefficient;
	const float low = step + hiss_low;
	hiss_low = low + step;
	const float k = 1.0f / HISS_Q;
	float band = k * hiss_bands[0].process(white, hiss_a1, hiss_a2, hiss_a3);
	band = k * hiss_bands[1].process(band, hiss_a1, hiss_a2, hiss_a3);
	const float out = ((1.0f - hiss_band_weight) * low + hiss_band_weight * band) * hiss_gain;
	hiss_gain += hiss_step;
	return out;
}

// The gain that brings a held voice at p_hertz to LOUDNESS: the power of the
// source's harmonics through the tilt and the formants, and of the noise.
float SynthFormantEngine::compute_norm(float p_hertz, const float *p_formants, const float *p_widths, const float *p_levels) {
	const float inv_rate = 1.0f / sample_rate;
	float wf[FORMANTS], k[FORMANTS], g[FORMANTS];
	for (int i = 0; i < FORMANTS; i++) {
		wf[i] = std::tan(PI_F * p_formants[i] * inv_rate);
		k[i] = p_widths[i] / p_formants[i];
		g[i] = (i & 1) ? -p_levels[i] : p_levels[i];
	}
	const float wt = tilt_coefficient / (1.0f - tilt_coefficient);
	// Every harmonic the source has, up to well past the highest formant.
	float top = 0.0f;
	for (int i = 0; i < FORMANTS; i++) {
		top = p_levels[i] > 0.0f ? MAX(top, p_formants[i]) : top;
	}
	const int count = CLAMP((int)(MIN(1.5f * top, 0.45f * sample_rate) / p_hertz) + 1, 1, MIN(harmonics, NORM_HARMONICS));
	norm_cost = MAX(32, 3 * count);
	// Growl puts lines half way between the harmonics too.
	const int parts = growl > 0.0f ? 2 : 1;
	// tan() of each line by turning a vector.
	const float turn = PI_F * MIN(p_hertz, 0.45f * sample_rate) * inv_rate / (float)parts;
	const float step_c = std::cos(turn), step_s = std::sin(turn);
	float c = step_c, s = step_s;
	float power = 0.0f;
	for (int line = 1; line <= count * parts; line++) {
		const float w = s / c;
		float re = 0.0f, im = 0.0f;
		for (int i = 0; i < FORMANTS; i++) {
			const float x = wf[i] * wf[i] - w * w;
			const float y = w * k[i] * wf[i];
			const float scale = g[i] * y / (x * x + y * y);
			re += scale * y;
			im += scale * x;
		}
		const float ratio = w / wt;
		const float harmonic = (float)line / (float)parts;
		const float share = parts == 1 ? 1.0f : (line % 2 == 0 ? 1.0f - 0.12f * growl : 0.12f * growl);
		power += share * (re * re + im * im) / (harmonic * harmonic * (1.0f + ratio * ratio));
		const float next = c * step_c - s * step_s;
		s = s * step_c + c * step_s;
		c = next;
	}
	// A low note has harmonics beyond the last one added. They are dense there:
	// each formant above gets those in its noise bandwidth.
	for (int i = 0; i < FORMANTS; i++) {
		if (count < harmonics && p_formants[i] > (float)count * p_hertz) {
			const float order = p_formants[i] / p_hertz;
			const float ratio = wf[i] / wt;
			power += g[i] * g[i] * 0.5f * PI_F * p_widths[i] / (p_hertz * order * order * (1.0f + ratio * ratio));
		}
	}
	power *= 0.5f;

	// The noise: flat up to NOISE_CORNER, then both low-passes, over the noise
	// bandwidth (pi / 2 widths) of each formant.
	float noise_power = 0.0f;
	for (int i = 0; i < FORMANTS; i++) {
		const float corner = p_formants[i] / NOISE_CORNER;
		const float tilt = wf[i] / wt;
		noise_power += g[i] * g[i] * PI_F * p_widths[i] / 44100.0f / ((1.0f + corner * corner) * (1.0f + tilt * tilt));
	}
	// Uniform noise in -1..1 has a variance of 1/3, here per Hertz as at 44.1 kHz.
	noise_norm = WHISPER * LOUDNESS / std::sqrt(MAX(noise_power / 3.0f, 1.0e-12f));
	return MIN(LOUDNESS / std::sqrt(MAX(power, 1.0e-12f)), MOST_NORM);
}

float SynthFormantEngine::update_singers(float p_note, float p_vibrato) {
	const float seconds = (float)samples / sample_rate;
	const float elapsed = (float)(samples - updated_at) / sample_rate;
	updated_at = samples;
	const float swell = CLAMP((seconds - VIBRATO_DELAY) / VIBRATO_DELAY, 0.0f, 1.0f);
	const float inv_period = 1.0f / (float)mod_update_rate;
	float highest = 0.0f;
	float sum = 0.0f;
	for (int i = 0; i < singers; i++) {
		Singer &singer = voices[i];
		const float wander = advance_sine(singer.wander_phase, 0.7f * elapsed);
		const float vibrato = advance_sine(singer.vibrato_phase, singer.vibrato_rate * (1.0f + 0.08f * wander) * elapsed);
		float semitones = p_note - 69.0f + p_vibrato * swell * vibrato;
		if (singers > 1) {
			semitones += singer.detune + 0.05f * advance_sine(singer.drift_phase, singer.drift_rate * elapsed);
		}
		sum += semitones;
		const float hertz = 440.0f * std::pow(2.0f, semitones / 12.0f);
		const float increment = MIN(hertz / sample_rate, 0.45f);
		highest = MAX(highest, increment);
		const float present = CLAMP((seconds - singer.onset) / 0.03f, 0.0f, 1.0f);
		const float gain = (singers > 1 && i > 0) ? present : 1.0f;
		if (fresh) {
			singer.increment = increment;
			singer.increment_step = 0.0f;
			singer.gain = gain;
			singer.gain_step = 0.0f;
		} else {
			singer.increment_step = (increment - singer.increment) * inv_period;
			singer.gain_step = (gain - singer.gain) * inv_period;
		}
	}
	const int harmonic_level = Tables::level_for(MIN(0.47f * sample_rate, 20000.0f) / (MAX(highest, 1.0e-6f) * sample_rate));
	table = tables().get(harmonic_level);
	harmonics = Tables::HARMONICS[harmonic_level];
	return sum / (float)singers + 69.0f;
}

void SynthFormantEngine::update_controls(const Ref<SynthNoteContext> &p_context) {
	SynthNoteContext *ctx = p_context.ptr();
	const float inv_period = 1.0f / (float)mod_update_rate;
	const float smooth = fresh ? 1.0f : 1.0f - std::exp(-(float)mod_update_rate / (SMOOTH_SECONDS * sample_rate));

	const float amplitude = read_parameter(FORMANT_AMPLITUDE, p_context);
	ending.judge(ctx, params[FORMANT_AMPLITUDE], amplitude, sample_rate);
	const float velocity = ctx->get_note() >= 0.0f && ctx->get_velocity() > 0.0f ? MIN(ctx->get_velocity(), 1.0f) : 0.0f;
	// The first period ramps from silence, over START_SECONDS at least.
	const float target = amplitude * velocity;
	const float most = 1.0f / (START_SECONDS * sample_rate);
	level_step = (target - level) * inv_period;
	if (samples < (int64_t)(START_SECONDS * sample_rate)) {
		level_step = CLAMP(level_step, -most, most);
	}

	const float throat = fresh ? 1.0f : 1.0f - std::exp(-(float)mod_update_rate / (THROAT_SECONDS * sample_rate));
	vowel += throat * (read_parameter(FORMANT_VOWEL, p_context) - vowel);
	size += throat * (read_parameter(FORMANT_SIZE, p_context) - size);
	tension += smooth * (read_parameter(FORMANT_TENSION, p_context) - tension);
	breath += smooth * (read_parameter(FORMANT_BREATH, p_context) - breath);
	growl += smooth * (read_parameter(FORMANT_GROWL, p_context) - growl);
	if (growl < 1.0e-4f) {
		growl = 0.0f;
	}
	// Mouth, nose and hiss are mostly left alone, and then cost next to nothing.
	if (fresh || mouth != 1.0f || nasal != 0.0f || hiss != 0.0f || is_moved(FORMANT_MOUTH) || is_moved(FORMANT_NASAL) || is_moved(FORMANT_HISS)) {
		const float quick = fresh ? 1.0f : 1.0f - std::exp(-(float)mod_update_rate / (MOUTH_SECONDS * sample_rate));
		follow(mouth, read_parameter(FORMANT_MOUTH, p_context), quick);
		follow(nasal, read_parameter(FORMANT_NASAL, p_context), quick);
		follow(hiss, read_parameter(FORMANT_HISS, p_context), quick);
		follow(hiss_tone, read_parameter(FORMANT_HISS_TONE, p_context), quick);
	}

	// The pitch of the note, and apart from it the vibrato, which the loudness
	// correction must not follow.
	float note = ctx->get_note();
	note = OutputStage::is_non_finite(note) ? 69.0f : CLAMP(note, -12.0f, 140.0f);
	note += pitch_offset + glide_offset + read_parameter(FORMANT_PITCH, p_context);
	if (OutputStage::is_non_finite(note)) {
		note = 69.0f;
	}
	ctx->set_sounding_note(note);
	const float heard = update_singers(note, read_parameter(FORMANT_VIBRATO, p_context));
	const float hertz = CLAMP(440.0f * std::pow(2.0f, (heard - 69.0f) / 12.0f), 1.0f, 0.45f * sample_rate);
	const float inv_rate = 1.0f / sample_rate;

	const float voiced = std::cos(0.5f * PI_F * breath);
	const float air = std::sin(0.5f * PI_F * breath);
	pulse_depth = 0.8f * (1.0f - breath);
	const float cutoff = MAX(tilt_hertz(tension), 1.5f * hertz);
	if (fresh || cutoff != tilt_key[0] || sample_rate != tilt_key[1]) {
		tilt_key[0] = cutoff;
		tilt_key[1] = sample_rate;
		tilt_coefficient = low_pass_coefficient(cutoff, sample_rate);
		noise_coefficient = low_pass_coefficient(NOISE_CORNER, sample_rate);
	}
	const bool reshaped = fresh || vowel != formant_key[0] || size != formant_key[1] || mouth != mouth_key[0] || nasal != mouth_key[1];
	if (reshaped) {
		mouth_key[0] = mouth;
		mouth_key[1] = nasal;
		formant_key[0] = vowel;
		formant_key[1] = size;
		update_formants(size);
	}
	const float first = MAX(table_hertz[0], hertz);
	if (reshaped || first != formant_key[2]) {
		formant_key[2] = first;
		tune_formants(first);
		for (int i = 0; i < FORMANTS; i++) {
			Resonator &resonator = bank[i];
			float formant = formant_hertz[i], width = formant_width[i], share = formant_level[i];
			if (mouth < 1.0f || nasal > 0.0f) {
				shape_formant(i, hertz, formant, width, share);
				shaped_hertz[i] = formant;
				shaped_width[i] = width;
				shaped_level[i] = share;
			}
			const float g = std::tan(PI_F * formant * inv_rate);
			const float k = width / formant;
			resonator.a1 = 1.0f / (1.0f + g * (g + k));
			resonator.a2 = g * resonator.a1;
			resonator.a3 = g * resonator.a2;
			const float gain = ((i & 1) ? -share : share) * k;
			resonator.gain_step = fresh ? 0.0f : (gain - resonator.gain) * inv_period;
			if (fresh) {
				resonator.gain = gain;
			}
		}
	} else {
		for (Resonator &resonator : bank) {
			resonator.gain_step = 0.0f;
		}
	}

	// The correction is for the pitch and formants of this very period. It costs
	// a few operations per harmonic and formant, so what only drifts (vibrato, a
	// slow glide) waits, longer with more harmonics. A jump does not.
	norm_age += mod_update_rate;
	const float key[7] = { hertz, vowel, size, tension, growl, mouth, nasal };
	const bool moved = !std::equal(key, key + 7, norm_key);
	const bool jumped = std::fabs(hertz - norm_key[0]) > 0.02f * norm_key[0] || std::fabs(vowel - norm_key[1]) > 0.02f ||
			std::fabs(size - norm_key[2]) > 0.01f * norm_key[2] || std::fabs(tension - norm_key[3]) > 0.02f ||
			std::fabs(mouth - norm_key[5]) > 0.05f || std::fabs(nasal - norm_key[6]) > 0.05f;
	if (fresh || (moved && (jumped || norm_age >= norm_cost))) {
		std::copy(key, key + 7, norm_key);
		// First, as the open one's call leaves noise_norm and norm_cost behind.
		const bool shaped = mouth < 1.0f || nasal > 0.0f;
		const float behind = shaped ? compute_norm(hertz, shaped_hertz, shaped_width, shaped_level) : 0.0f;
		norm_goal = compute_norm(hertz, formant_hertz, formant_width, formant_level);
		// A closed mouth IS quieter: its own level is found and then turned down.
		shape_ratio = shaped ? CLAMP(behind / norm_goal, 0.1f, 10.0f) : 1.0f;
		norm_age = 0;
	}

	// The hiss's filter costs a little to set, so it follows in small steps.
	if (hiss > 0.0f && (std::fabs(hiss_tone - hiss_key[0]) > 0.005f || std::fabs(size - hiss_key[1]) > 0.01f * size || sample_rate != hiss_key[2])) {
		hiss_key[0] = hiss_tone;
		hiss_key[1] = size;
		hiss_key[2] = sample_rate;
		tune_hiss();
	}
	const float hiss_target = hiss * hiss_norm;
	if (fresh || (hiss == 0.0f && std::fabs(hiss_gain) < 1.0e-6f)) {
		hiss_gain = hiss_target;
		hiss_step = 0.0f;
	} else {
		hiss_step = (hiss_target - hiss_gain) * inv_period;
	}

	// What is past the formants: the closing and the hiss.
	if (fresh || colored || mouth < 1.0f || nasal > 0.0f || hiss > 0.0f) {
		update_mouth(inv_period);
	}

	// Growl takes level away in every other period; some is given back.
	const float rough = 1.0f + 0.6f * growl;
	const float voiced_target = voiced * rough / std::sqrt((float)singers);
	const float noise_target = air * noise_norm;
	const float norm_target = norm_goal;
	const float rise = 1.0f - std::exp(-(float)mod_update_rate / (RISE_SECONDS * sample_rate));
	if (fresh) {
		voiced_gain = voiced_target;
		noise_gain = noise_target;
		norm = norm_target;
		voiced_step = noise_step = norm_step = 0.0f;
	} else {
		voiced_step = (voiced_target - voiced_gain) * inv_period;
		noise_step = (noise_target - noise_gain) * inv_period;
		// Down with the pitch and the formants, on the same line. Up more slowly,
		// while what rang at the old place dies away.
		norm_step = (norm_target < norm ? 1.0f : rise) * (norm_target - norm) * inv_period;
	}
	fresh = false;
}

// A glottal period begins: what growl does to it.
void SynthFormantEngine::start_period(Singer &p_singer) {
	p_singer.odd = !p_singer.odd;
	if (growl == 0.0f) {
		p_singer.period_factor = 1.0f;
		p_singer.period_gain = 1.0f;
		return;
	}
	// Every other period longer and weaker (an octave below), and none alike.
	const float jitter = 2.0f * next_random(p_singer.growl_state) - 1.0f;
	const float shimmer = next_random(p_singer.growl_state);
	p_singer.period_factor = 1.0f + growl * ((p_singer.odd ? 0.05f : -0.05f) + 0.09f * jitter);
	p_singer.period_gain = 1.0f - growl * ((p_singer.odd ? 0.6f : 0.0f) + 0.35f * shimmer);
}

float SynthFormantEngine::next_sample() {
	float source = 0.0f;
	for (int i = 0; i < singers; i++) {
		Singer &singer = voices[i];
		singer.gain_now += MIN(6.0f * singer.increment, 1.0f) * (singer.period_gain - singer.gain_now);
		source += read_table(table, singer.phase) * singer.gain_now * singer.gain;
		singer.phase += MIN(singer.increment * singer.period_factor, 0.49f);
		if (singer.phase >= 1.0) {
			singer.phase -= 1.0;
			start_period(singer);
		}
		singer.increment += singer.increment_step;
		singer.gain += singer.gain_step;
	}
	source *= voiced_gain;

	float air = 0.0f;
	if (noise_gain != 0.0f || noise_step != 0.0f) {
		const float white = (2.0f * next_random(noise_state) - 1.0f) * std::sqrt(sample_rate / 44100.0f);
		const float step = (white - noise_low) * noise_coefficient;
		const float low = step + noise_low;
		noise_low = low + step;
		const float open = 1.0f + pulse_depth * (1.0f - 2.0f * std::fabs(2.0f * (float)voices[0].phase - 1.0f));
		const float breathed = (low * open * noise_gain - air_state) * tilt_coefficient;
		air = breathed + air_state;
		air_state = air + breathed;
	}

	const float step = (source - tilt_state) * tilt_coefficient;
	const float smoothed = step + tilt_state;
	tilt_state = smoothed + step;
	const float tilted = smoothed * norm + air;

	float out = 0.0f;
	for (Resonator &resonator : bank) {
		out += resonator.process(tilted) * resonator.gain;
		resonator.gain += resonator.gain_step;
	}
	if (colored) {
		out *= mouth_gain;
		mouth_gain += mouth_step;
		if (hiss_gain != 0.0f || hiss_step != 0.0f) {
			out += next_hiss();
		}
	}
	out *= level;
	level += level_step;
	voiced_gain += voiced_step;
	noise_gain += noise_step;
	norm += norm_step;

	// Above 0.9 the output bends and stays under 1.
	const float magnitude = std::fabs(out);
	if (magnitude > 0.9f) {
		out = std::copysign(0.9f + 0.099f * std::tanh((magnitude - 0.9f) * 10.0f), out);
	}
	return out;
}

float SynthFormantEngine::next_fade_sample() {
	if (fade_frames == 0) {
		return 0.0f;
	}
	const float sample = fade[fade_start];
	fade[fade_start] = 0.0f;
	fade_start = (fade_start + 1) % FADE_CAPACITY;
	fade_frames--;
	return sample;
}

PackedFloat32Array SynthFormantEngine::process_block(int buffer_size, const Ref<SynthNoteContext> &context, const bool &use_fast_pitch) {
	PackedFloat32Array output_buffer;
	if (buffer_size <= 0) {
		return output_buffer;
	}
	output_buffer.resize(buffer_size);
	render(output_buffer.ptrw(), buffer_size, context, use_fast_pitch);
	return output_buffer;
}

void SynthFormantEngine::render(float *out, int frames, const Ref<SynthNoteContext> &context, bool use_fast_pitch) {
	if (!context.is_valid()) {
		std::fill(out, out + frames, 0.0f);
		return;
	}
	SynthNoteContext *ctx = context.ptr();
	// note_on again on the same context is a new note.
	if (ctx->get_is_note_triggered()) {
		start_note(ctx);
	}
	// A release or a changed number takes effect at once, not at the next update.
	bool update_now = ctx->get_is_note_on() != was_note_on;
	was_note_on = ctx->get_is_note_on();
	for (int i = 0; i < FORMANT_PARAM_COUNT; i++) {
		const float base = params[i] ? params[i]->get_base_value() : 0.0f;
		update_now = update_now || base != last_bases[i];
		last_bases[i] = base;
	}

	EffectChain *chain = effect_chain.is_valid() ? effect_chain.ptr() : nullptr;
	const double seconds_per_sample = 1.0 / (double)sample_rate;
	double time = ctx->get_absolute_time();

	for (int i = 0; i < frames; i++) {
		ctx->update_time(time);
		time += seconds_per_sample;
		if (ctx->is_note_finished()) {
			ending.set_ended();
		}
		float sample = 0.0f;
		if (sounding && !ending.is_ended()) {
			// A glide moves in control periods, counted from its start.
			if (glide_frames > 0) {
				if (glide_pos % mod_update_rate == 0 || glide_pos >= glide_frames) {
					if (glide_pos >= glide_frames) {
						glide_offset = 0.0f;
						glide_frames = 0;
					} else {
						glide_offset = glide_from * (float)(1.0 - (double)glide_pos / (double)glide_frames);
					}
					ctx->set_glide_offset(glide_offset);
					update_now = true;
				}
				glide_pos++;
			}
			if (counter == 0 || update_now) {
				update_now = false;
				update_controls(context);
				counter = mod_update_rate;
			}
			counter--;
			const float gain = ending.next_gain(ctx);
			if (!ending.is_ended()) {
				sample = next_sample() * gain;
				samples++;
			}
		}
		sample += next_fade_sample();
		if (chain) {
			sample = chain->process_sample(sample, context);
		}
		out[i] = sample;
	}
	ctx->set_absolute_time(time);
}

void SynthFormantEngine::fade_out_note() {
	if (!sounding || ending.is_ended() || samples == 0 || level == 0.0f) {
		return;
	}
	// The voice goes on for a few milliseconds, its settings held, under a
	// raised cosine that starts at 1 with no slope.
	const int length = CLAMP((int)(STEAL_FADE_SECONDS * sample_rate), 1, (int)FADE_CAPACITY);
	level_step = voiced_step = noise_step = norm_step = 0.0f;
	mouth_step = hiss_step = 0.0f;
	for (int i = 0; i < singers; i++) {
		voices[i].increment_step = voices[i].gain_step = 0.0f;
	}
	for (Resonator &resonator : bank) {
		resonator.gain_step = 0.0f;
	}
	for (int i = 0; i < length; i++) {
		const float weight = 0.5f + 0.5f * std::cos(PI_F * (float)i / (float)length);
		fade[(fade_start + i) % FADE_CAPACITY] += next_sample() * weight;
	}
	fade_frames = MAX(fade_frames, length);
	level = 0.0f;
	sounding = false;
}

void SynthFormantEngine::forget_output() {
	std::fill(fade, fade + FADE_CAPACITY, 0.0f);
	fade_start = 0;
	fade_frames = 0;
	level = 0.0f;
}

void SynthFormantEngine::reset() {
	clear_state();
	forget_output();
	sounding = false;
	notes = 0;
	AudioStreamGeneratorEngine::reset();
}

void SynthFormantEngine::reset_realtime() {
	// The next update works everything out again.
	clear_state();
	forget_output();
	fresh = true;
	counter = 0;
	AudioStreamGeneratorEngine::reset_realtime();
}

Ref<AudioStreamGeneratorEngine> SynthFormantEngine::duplicate() const {
	Ref<SynthFormantEngine> copy = memnew(SynthFormantEngine);
	copy->set_singers(singers);
	copy->set_mod_update_rate(mod_update_rate);
	copy->set_reset_phase_on_note(reset_phase_on_note);
	copy->set_sample_rate(get_sample_rate());

	const Array names = parameters.keys();
	for (int i = 0; i < names.size(); i++) {
		const String name = names[i];
		const Ref<ModulatedParameter> param = parameters[name];
		if (param.is_valid()) {
			copy->set_parameter(name, param->duplicate());
		}
	}
	if (effect_chain.is_valid()) {
		copy->set_effect_chain(effect_chain->duplicate());
	}
	return copy;
}

} // namespace godot
