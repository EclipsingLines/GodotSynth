// Granular playback: a note is a stream of short overlapping windowed pieces
// ("grains") of the recording, read around a playhead that moves at its own speed.
//
// The output is the grains' windows times what they read, divided by the sum of
// the windows: where all grains read the same place (speed 1, no spray) that is
// the recording itself. Grains that read different places add up in power, not
// in amplitude, so there the result is raised by coherence_gain().

#include "sample_engine.h"
#include <cmath>

namespace godot {

namespace {

constexpr int WINDOW_STEPS = 1024;
// The rise of a raised cosine, 0 to 1. Built before any engine plays.
float window_table[WINDOW_STEPS + 2];

constexpr int GAIN_PERIOD = 16; // Samples between two level corrections.
// Below this sum of windows the output is left to fall: only there is a gap
// between grains, which must not be a step.
constexpr float WINDOW_FLOOR = 0.25f;
constexpr double MIN_GRAIN = 32.0; // Samples.
// Grains this far apart in the file (seconds) count as unrelated.
constexpr double ALIKE_SECONDS = 0.0005;
// Lining up: how far from its own place a grain may move, how much of the wave
// is compared, and how alike it must be to count as the same.
constexpr double SEARCH_SECONDS = 0.006;
constexpr int COMPARED = 96; // Points, COARSE frames apart.
constexpr int COARSE = 4;
constexpr float ALIKE = 0.5f;
constexpr double END_SECONDS = 0.003; // The fade when the playhead leaves the file.
constexpr double EDGE_SECONDS = 0.001; // Of a grain at an end of the file that is not zero.
constexpr double MAX_RATE = 4096.0;

float next_random(uint32_t &r_state) {
	uint32_t x = r_state; // xorshift32
	x ^= x << 13;
	x ^= x >> 17;
	x ^= x << 5;
	r_state = x;
	return (float)(x >> 8) * (1.0f / 16777216.0f); // 0 up to 1.
}

} // namespace

void SynthSampleEngine::build_window() {
	// Once; engines are made on the main thread and on workers.
	static const bool built = [] {
		for (int i = 0; i <= WINDOW_STEPS + 1; i++) {
			window_table[i] = 0.5f - 0.5f * std::cos(3.14159265358979f * (float)MIN(i, WINDOW_STEPS) / (float)WINDOW_STEPS);
		}
		return true;
	}();
	(void)built;
}

bool SynthSampleEngine::is_stereo() const {
	return settings.data && (settings.data->is_stereo() || (settings.granular && wide));
}

bool SynthSampleEngine::speed_is_modulated() const {
	return params[SAMPLE_SPEED] && params[SAMPLE_SPEED]->get_mod_source_ptr() != nullptr;
}

bool SynthSampleEngine::plays_once() const {
	if (!settings.one_shot || !settings.granular) {
		return settings.one_shot;
	}
	// A frozen or modulated playhead may never arrive: then note-off counts.
	return !speed_is_modulated() && !(params[SAMPLE_SPEED] && params[SAMPLE_SPEED]->get_base_value() == 0.0f);
}

void SynthSampleEngine::start_grains(uint32_t p_seed) {
	for (Grain &grain : grains) {
		grain.length = 0;
	}
	// splitmix32's finaliser; never 0, which would stop the generator.
	uint32_t x = p_seed + 0x9e3779b9u;
	x = (x ^ (x >> 16)) * 0x21f0aaadu;
	x = (x ^ (x >> 15)) * 0x735a2d97u;
	x ^= x >> 15;
	random_state = x != 0 ? x : 1u;
	next_grain = 0.0;
	lead = lead_shift = 0.0;
	has_lead = false;
	head_step = head_step_change = 0.0;
	head_waits = false;
	spread_gain = 1.0f;
	spread_gain_step = 0.0f;
	gain_counter = 0;
}

// The first frame of the loop, and the frames after which it repeats.
double SynthSampleEngine::loop_low() const {
	return loop.kind == Loop::PINGPONG ? loop.last - loop.length : loop.last - loop.length + 1;
}

double SynthSampleEngine::loop_period() const {
	return loop.kind == Loop::PINGPONG || loop.kind == Loop::MIRROR ? 2.0 * loop.length : loop.length;
}

// Many sounds repeat themselves, a voice every few milliseconds. A grain that
// starts in step with the one before adds to it; out of step the two would
// cancel in part and the pitch would waver. The left side decides for both.
double SynthSampleEngine::line_up(double p_place, bool &r_alike) const {
	const int count = settings.data->frames;
	const float *data = settings.data->left.data();
	const auto at = [&](int64_t p_index) {
		const int i = frame(p_index);
		return data[settings.reverse ? count - 1 - i : i];
	};
	const int64_t from = (int64_t)lead;
	float wanted[COMPARED];
	float wanted_power = 0.0f;
	for (int k = 0; k < COMPARED; k++) {
		wanted[k] = at(from + k * COARSE);
		wanted_power += wanted[k] * wanted[k];
	}
	// How alike the wave p_offset frames on is, -1 to 1.
	const auto likeness = [&](int64_t p_offset) {
		float dot = 0.0f;
		float power = 0.0f;
		for (int k = 0; k < COMPARED; k++) {
			const float value = at(from + p_offset + k * COARSE);
			dot += wanted[k] * value;
			power += value * value;
		}
		return power > 1.0e-9f ? dot / std::sqrt(power * wanted_power) : 0.0f;
	};

	r_alike = false;
	if (wanted_power < 1.0e-6f) {
		return p_place;
	}
	const int64_t middle = (int64_t)std::llround(p_place - lead);
	const int reach = (int)(SEARCH_SECONDS * settings.file_rate);
	int64_t best = middle;
	float best_likeness = likeness(middle);
	// Outwards from the grain's own place, which wins a draw.
	for (int d = COARSE; d <= reach; d += COARSE) {
		for (const int64_t offset : { middle - d, middle + d }) {
			const float found = likeness(offset);
			if (found > best_likeness + 1.0e-4f) {
				best_likeness = found;
				best = offset;
			}
		}
	}
	const int64_t coarse = best;
	for (int d = 1; d < COARSE; d++) {
		for (const int64_t offset : { coarse - d, coarse + d }) {
			const float found = likeness(offset);
			if (found > best_likeness + 1.0e-4f) {
				best_likeness = found;
				best = offset;
			}
		}
	}
	r_alike = best_likeness > ALIKE;
	return MAX(lead + (double)best, 0.0);
}

// No longer than a file that does not loop lasts at this pitch.
double SynthSampleEngine::grain_length(double p_pace) const {
	const double length = MAX((double)grain_seconds * sample_rate, MIN_GRAIN);
	if (loop.kind != Loop::NONE) {
		return length;
	}
	return MIN(length, MAX((double)settings.data->frames / MAX(p_pace, 1.0e-9), MIN_GRAIN));
}

// A grain that began p_age samples ago. With p_at_playhead it reads the
// playhead's place now, so that the grains of a new note agree.
void SynthSampleEngine::spawn_grain(int p_age, bool p_at_playhead) {
	// Always four draws, so that a seed gives the same grains whatever is set.
	const float draw_place = next_random(random_state) * 2.0f - 1.0f;
	const float draw_pitch = next_random(random_state) * 2.0f - 1.0f;
	const float draw_pan = next_random(random_state) * 2.0f - 1.0f;
	Grain *grain = nullptr;
	for (Grain &candidate : grains) {
		if (candidate.length == 0) {
			grain = &candidate;
			break;
		}
	}
	if (!grain) {
		return;
	}

	const double count = settings.data->frames;
	const double rate = pitch_spray > 0.0f ? std::pow(2.0, (double)(draw_pitch * pitch_spray) / 12.0) : 1.0;
	const double pace = MIN(MAX(step * rate, 1.0e-9), MAX_RATE);
	const double length = grain_length(pace);

	const double offset = (double)grain_position * count + (double)(draw_place * spray) * settings.file_rate;
	double place = position + offset;
	if (loop.kind != Loop::NONE) {
		if (place < 0.0) {
			place += std::ceil(-place / loop_period()) * loop_period();
		}
	} else if (offset != 0.0 || head_waits || head_step < pace * 0.999) {
		// Somewhere it has a whole grain to read. A playhead that runs as fast
		// as its grains is left alone: they are the recording itself.
		place = CLAMP(place, 0.0, MAX(count - 1.0 - length * pace, 0.0));
	} else {
		place = CLAMP(place, 0.0, count - 1.0);
	}

	// Not where scatter is asked for, and not where the two already agree.
	double shift = 0.0;
	if (!p_at_playhead && has_lead && spray == 0.0f && pitch_spray == 0.0f && std::fabs(place - lead) >= 1.0) {
		bool alike = false;
		place = line_up(place, alike);
		shift = alike ? place - lead + lead_shift : 0.0;
	} else if (has_lead && std::fabs(place - lead) < 1.0) {
		shift = lead_shift;
	}
	lead = place;
	lead_shift = shift;
	has_lead = true;

	grain->position = place;
	grain->shift = shift;
	grain->rate = rate;
	grain->length = (int)length;
	grain->age = p_at_playhead ? p_age : 0;
	// Hann from an overlap of 2 on. Below that a flat top with shorter sides,
	// which cross into the next grain's without a dip.
	grain->fade = (float)(length * CLAMP(1.0 - 1.0 / overlap, 0.25, 0.5));
	if (spread > 0.0f && is_stereo()) {
		// Equal power, 1 and 1 in the middle.
		const float angle = (draw_pan * spread + 1.0f) * 0.785398163397448f;
		grain->left = 1.41421356237f * std::cos(angle);
		grain->right = 1.41421356237f * std::sin(angle);
	} else {
		grain->left = grain->right = 1.0f;
	}
}

float SynthSampleEngine::window(const Grain &p_grain) const {
	const float from_edge = MIN((float)p_grain.age + 0.5f, (float)(p_grain.length - p_grain.age) - 0.5f);
	if (from_edge >= p_grain.fade) {
		return 1.0f;
	}
	const float at = MAX(from_edge, 0.0f) / p_grain.fade * (float)WINDOW_STEPS;
	const int i = (int)at;
	return window_table[i] + (window_table[i + 1] - window_table[i]) * (at - (float)i);
}

// read(), with a shortcut for the frames that need no mapping.
float SynthSampleEngine::grain_read(const float *p_data, double p_position) const {
	const int64_t whole = (int64_t)p_position;
	const float t = (float)(p_position - (double)whole);
	const int64_t last = loop.kind == Loop::NONE ? settings.data->frames - 1 : loop.last;
	if (settings.reverse || whole < 1 || whole + 2 > last) {
		return read(p_data, whole, t);
	}
	const float y0 = p_data[whole - 1];
	const float y1 = p_data[whole];
	const float y2 = p_data[whole + 1];
	const float y3 = p_data[whole + 2];
	const float c1 = 0.5f * (y2 - y0);
	const float c2 = y0 - 2.5f * y1 + 2.0f * y2 - 0.5f * y3;
	const float c3 = 0.5f * (y3 - y0) + 1.5f * (y1 - y2);
	return ((c3 * t + c2) * t + c1) * t + y1;
}

// The sum of the windows over the root of the expected power of their sum: 1
// when all grains read the same place, up to the root of their number when they
// are unrelated. Two grains are alike as far as they read close to each other.
float SynthSampleEngine::coherence_gain() const {
	const double near = ALIKE_SECONDS * settings.file_rate;
	const double period = loop.kind == Loop::NONE ? 0.0 : loop_period();
	float weights[GRAINS];
	double places[GRAINS];
	int count = 0;
	for (const Grain &grain : grains) {
		if (grain.length != 0) {
			weights[count] = window(grain);
			places[count] = grain.position - grain.shift;
			count++;
		}
	}
	float sum = 0.0f;
	float power = 0.0f;
	for (int i = 0; i < count; i++) {
		sum += weights[i];
		power += weights[i] * weights[i];
		for (int j = i + 1; j < count; j++) {
			double apart = std::fabs(places[i] - places[j]);
			if (period > 0.0 && apart >= near) {
				apart = std::fmod(apart, period);
				apart = MIN(apart, period - apart);
			}
			if (apart < near) {
				power += 2.0f * weights[i] * weights[j] * (float)(1.0 - apart / near);
			}
		}
	}
	return power > 1.0e-6f ? MAX(sum / std::sqrt(power), 1.0f) : 1.0f;
}

bool SynthSampleEngine::next_grains(float &r_left, float &r_right) {
	const SampleData *data = settings.data.get();
	const double end = data->frames - 1;
	float leaving = 1.0f;
	if (loop.kind == Loop::NONE) {
		if (speed_is_modulated()) {
			// It may turn back: the playhead waits at the end.
			const double held_in = CLAMP(position, 0.0, end);
			head_waits = held_in != position;
			position = held_in;
		} else if (head_step != 0.0) {
			const double left = (head_step > 0.0 ? end - position : position) / std::fabs(head_step);
			if (left < 0.0) {
				return false;
			}
			const double length = END_SECONDS * sample_rate;
			if (left < length) {
				leaving = (float)(left / length);
			}
		}
	} else if (head_step < 0.0) {
		while (position < loop_low()) {
			position += loop_period();
		}
	}

	while (next_grain <= 0.0) {
		spawn_grain(0, false);
		const double length = grain_length(step);
		// Unevenly, so that the stream does not buzz at the grain rate.
		const float uneven = 0.05f + 0.2f * CLAMP(overlap - 1.0f, 0.0f, 1.0f);
		next_grain += MAX(length / overlap * (1.0f + uneven * (next_random(random_state) * 2.0f - 1.0f)), 1.0);
	}
	next_grain -= 1.0;

	if (gain_counter == 0) {
		const float target = coherence_gain();
		spread_gain_step = samples == 0 ? 0.0f : (target - spread_gain) / (float)GAIN_PERIOD;
		if (samples == 0) {
			spread_gain = target;
		}
		gain_counter = GAIN_PERIOD;
	}
	gain_counter--;

	const bool stereo_file = data->is_stereo();
	float sum_left = 0.0f;
	float sum_right = 0.0f;
	float windows = 0.0f;
	for (Grain &grain : grains) {
		if (grain.length == 0) {
			continue;
		}
		const float weight = window(grain);
		windows += weight;
		const double pace = MIN(step * grain.rate, MAX_RATE);
		float heard = weight;
		if (loop.kind == Loop::NONE) {
			// Past the file there is nothing; near an end that is not zero the
			// grain fades, as a plain note does.
			const double left = (end - grain.position) / MAX(pace, 1.0e-9);
			const double edge = MIN(EDGE_SECONDS * sample_rate, 0.25 * data->frames / MAX(pace, 1.0e-9));
			if (grain.position > end) {
				heard = 0.0f;
			} else if (end_fade_wanted && edge >= 1.0 && left < edge) {
				heard *= (float)(left / edge);
			}
		}
		if (heard > 0.0f) {
			const float l = grain_read(data->left.data(), grain.position);
			const float r = stereo_file ? grain_read(data->right.data(), grain.position) : l;
			sum_left += l * heard * grain.left;
			sum_right += r * heard * grain.right;
		}
		grain.position += pace;
		if (++grain.age >= grain.length) {
			grain.length = 0;
		}
	}

	float gain = level * leaving * spread_gain / MAX(windows, WINDOW_FLOOR);
	if (samples < fade_in) {
		gain *= (float)samples / (float)fade_in;
	}
	r_left = sum_left * gain;
	r_right = sum_right * gain;

	position += head_step;
	lead += MIN(step, MAX_RATE);
	head_step += head_step_change;
	spread_gain += spread_gain_step;
	step += step_change;
	level += level_step;
	return true;
}

} // namespace godot
