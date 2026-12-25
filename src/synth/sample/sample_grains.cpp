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
// Lining up: how far either way a grain may move from its own place, how much
// of the wave is compared, and how alike it must be to count as the same. Both
// spans are no longer than the grain, and the number of points is fixed, so the
// work a second does not grow as grains get shorter.
constexpr double SEARCH_SECONDS = 0.013; // Either way: a period of 40 Hz.
constexpr double COMPARE_SECONDS = 0.02;
constexpr int POINTS = 32; // Shared by the two sides of a stereo file.
constexpr double SHORTEST_LINED = 0.001; // Seconds: below it, no lining up.
// Where the means of frames have lost most of the wave, its content is high and
// its periods are short: it is compared frame by frame over a short way.
constexpr float LOST = 0.5f;
constexpr double FINE_SECONDS = 0.0015;
constexpr float ALIKE = 0.6f;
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
	const ModulatedParameter *speed = params[SAMPLE_SPEED];
	return speed && speed->get_mod_source_ptr() != nullptr && speed->get_mod_amount() != 0.0f;
}

float SynthSampleEngine::fixed_speed() const {
	const ModulatedParameter *speed = params[SAMPLE_SPEED];
	if (!speed) {
		return 1.0f;
	}
	// A source with no amount still says what the value is.
	return speed->get_mod_source_ptr() ? speed->get_value_for(0.0f) : speed->get_base_value();
}

bool SynthSampleEngine::plays_once() const {
	if (!settings.one_shot || !settings.granular) {
		return settings.one_shot;
	}
	// A frozen or modulated playhead may never arrive: then note-off counts.
	return !speed_is_modulated() && fixed_speed() != 0.0f;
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
	exit_level = 1.0f;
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

int64_t SynthSampleEngine::file_frame(int64_t p_frame) const {
	const int64_t i = frame(p_frame);
	return settings.reverse ? settings.data->frames - 1 - i : i;
}

// Many sounds repeat themselves, a voice every few milliseconds. A grain that
// starts in step with the one before adds to it; out of step the two would
// cancel in part and the pitch would waver.
double SynthSampleEngine::line_up(double p_place, double p_length, double p_highest, bool &r_alike) const {
	r_alike = false;
	if (p_length < SHORTEST_LINED * sample_rate) {
		return p_place;
	}
	const SampleData *data = settings.data.get();
	const int sides = data->is_stereo() ? 2 : 1;
	const int points = POINTS / sides;
	const double span = p_length / sample_rate * settings.file_rate; // Frames.
	const int compared = (int)MIN(COMPARE_SECONDS * settings.file_rate, span);
	const int64_t from = (int64_t)lead;
	// Frames that are their own place in the file, which need no mapping.
	const int64_t plain = settings.reverse ? -1 : (loop.kind == Loop::NONE ? data->frames - 1 : loop.last);
	const int64_t lowest = (int64_t)std::ceil(-lead);
	const int64_t highest = (int64_t)MIN(p_highest - lead, 1.0e15);

	// The wave the last grain goes on with, at p_stride frames a point.
	float wanted[POINTS];
	float wanted_power = 0.0f;
	const float *source[2] = {};
	int shift = 0;
	int stride = 1;
	const auto value = [&](int p_side, int64_t p_frame) {
		const int64_t i = p_frame >= 0 && p_frame <= plain ? p_frame : file_frame(p_frame);
		return source[p_side][i >> shift];
	};
	const auto take = [&](int p_level, int p_step) {
		shift = p_level + 1;
		stride = MAX(p_step, 1);
		source[0] = p_level < 0 ? data->left.data() : data->coarse_left[p_level].data();
		if (sides == 2) {
			source[1] = p_level < 0 ? data->right.data() : data->coarse_right[p_level].data();
		}
		wanted_power = 0.0f;
		for (int c = 0; c < sides; c++) {
			for (int k = 0; k < points; k++) {
				const float v = value(c, from + k * (int64_t)stride);
				wanted[c * points + k] = v;
				wanted_power += v * v;
			}
		}
	};
	// How alike the wave p_offset frames on is, -1 to 1. Both sides together,
	// so that opposite phases do not cancel.
	const auto likeness = [&](int64_t p_offset) {
		float dot = 0.0f;
		float power = 0.0f;
		for (int c = 0; c < sides; c++) {
			for (int k = 0; k < points; k++) {
				const float v = value(c, from + p_offset + k * (int64_t)stride);
				dot += wanted[c * points + k] * v;
				power += v * v;
			}
		}
		return power > 1.0e-9f ? dot / std::sqrt(power * wanted_power) : 0.0f;
	};

	const int64_t middle = (int64_t)std::llround(p_place - lead);
	int64_t best = middle;
	float best_likeness = -2.0f;
	const auto try_offset = [&](int64_t p_offset) {
		if (p_offset < lowest || p_offset > highest) {
			return;
		}
		const float found = likeness(p_offset);
		if (found > best_likeness + 1.0e-4f) {
			best_likeness = found;
			best = p_offset;
		}
	};
	// Outwards from the grain's own place, which wins a draw.
	const auto search = [&](int64_t p_middle, int64_t p_reach, int p_step) {
		try_offset(p_middle);
		for (int64_t d = p_step; d <= p_reach; d += p_step) {
			try_offset(p_middle - d);
			try_offset(p_middle + d);
		}
	};

	// Closer in by halves around the best.
	const auto refine = [&](int p_step) {
		for (int step_left = p_step / 2; step_left >= 1; step_left /= 2) {
			const int64_t around = best;
			try_offset(around - step_left);
			try_offset(around + step_left);
		}
	};

	int level = SampleData::coarse_level(settings.file_rate);
	if (level >= 0 && data->coarse_left[level].empty()) {
		level = -1; // Never for an engine of a configuration.
	}
	const int size = 1 << (level + 1);
	bool fine = false;
	if (level >= 0) {
		const int step = compared / (points * size) * size;
		take(-1, MAX(step, size));
		const float full = wanted_power;
		take(level, MAX(step, size));
		fine = wanted_power < LOST * full;
	}
	if (!fine) {
		take(level, compared / (points * size) * size);
		if (wanted_power < 1.0e-6f) {
			return p_place;
		}
		// Whole means apart from the last grain, where they compare like with like.
		const int64_t reach = (int64_t)MIN(SEARCH_SECONDS * settings.file_rate, 0.5 * span);
		const int64_t whole = (int64_t)std::llround((double)middle / size) * size;
		search(whole, reach / size * size, size);
		if (level >= 0 && best_likeness > -2.0f) {
			// Then frame by frame around the best.
			const int64_t coarse = best;
			take(-1, compared / points);
			best_likeness = -2.0f;
			try_offset(coarse);
			refine(size);
		}
	} else {
		take(-1, MIN(compared / points, 3));
		if (wanted_power < 1.0e-6f) {
			return p_place;
		}
		search(middle, (int64_t)MIN(FINE_SECONDS * settings.file_rate, 0.125 * span), 2);
		refine(2);
	}
	if (best_likeness <= -2.0f) {
		return p_place; // Nowhere to look.
	}
	r_alike = best_likeness > ALIKE;
	// Between two frames, by the parabola through the best and its neighbours:
	// else the rounding of one grain after another would put the pitch off.
	double between = 0.0;
	if (best > lowest && best < highest) {
		const float before = likeness(best - 1);
		const float after = likeness(best + 1);
		const float bend = before - 2.0f * best_likeness + after;
		if (bend < -1.0e-7f) {
			between = CLAMP(0.5f * (before - after) / bend, -0.5f, 0.5f);
		}
	}
	return MAX(lead + (double)best + between, 0.0);
}

// No longer than half of a file that does not loop lasts at this pitch, so that
// there is room to line it up.
double SynthSampleEngine::grain_length(double p_pace) const {
	const double length = MAX((double)grain_seconds * sample_rate, MIN_GRAIN);
	if (loop.kind != Loop::NONE) {
		return length;
	}
	return MIN(length, MAX(0.5 * settings.data->frames / MAX(p_pace, 1.0e-9), MIN_GRAIN));
}

// A grain that began p_age samples ago. With p_at_playhead it reads the
// playhead's place now, so that the grains of a new note agree.
void SynthSampleEngine::spawn_grain(int p_age, bool p_at_playhead) {
	// Always three draws, so that a seed gives the same grains whatever is set.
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
		// Inside the file as far as its own place is.
		const double highest = loop.kind == Loop::NONE ? MAX(place, count - 1.0 - length * pace) : 1.0e18;
		place = line_up(place, length, highest, alike);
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
		} else {
			// Full while the playhead is inside, down to 0 as it gets to the end
			// it moves towards. No faster than that: a speed changed on a
			// sounding note can put it outside all at once.
			const float slew = (float)(1.0 / (END_SECONDS * sample_rate));
			float target = 1.0f;
			if (head_step != 0.0) {
				const double left = (head_step > 0.0 ? end - position : position) / std::fabs(head_step);
				target = (float)CLAMP(left / (END_SECONDS * sample_rate), 0.0, 1.0);
				if (left < 0.0 && (samples == 0 || exit_level <= slew)) {
					return false;
				}
			}
			if (samples == 0) {
				exit_level = target;
			} else {
				exit_level = target < exit_level ? MAX(target, exit_level - slew) : MIN(target, exit_level + slew);
			}
			leaving = exit_level;
		}
	} else if (head_step < 0.0 && position < loop_low()) {
		position += std::ceil((loop_low() - position) / loop_period()) * loop_period();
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
