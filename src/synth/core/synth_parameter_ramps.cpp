#include "synth_parameter_ramps.h"
#include <cmath>

namespace godot {

int SynthParameterRamps::size_of(const Ramp &p_ramp) {
	const int size = (int)p_ramp.set->parameters.size();
	return size < MAX_PARAMETERS ? size : MAX_PARAMETERS;
}

int SynthParameterRamps::find(const SynthParameterSet &p_set) const {
	const SynthNoteValue *key = p_set.key();
	for (int i = 0; i < count; i++) {
		if (ramps[i].set->key() == key) {
			return i;
		}
	}
	return -1;
}

void SynthParameterRamps::remove(int p_index) {
	for (int i = p_index; i < count - 1; i++) {
		ramps[i] = ramps[i + 1];
	}
	ramps[--count].set.reset();
}

float SynthParameterRamps::value_at(const Ramp &p_ramp, float p_from, int64_t p_frame) {
	const int64_t done = p_frame - p_ramp.start;
	if (done >= p_ramp.length) {
		return p_ramp.to;
	}
	const double from = p_from;
	const double to = p_ramp.to;
	const double t = done > 0 ? (double)done / (double)p_ramp.length : 0.0;
	if (p_ramp.set->geometric && from > 0.0 && to > 0.0) {
		return (float)(from * std::pow(to / from, t));
	}
	return (float)(from + (to - from) * t);
}

void SynthParameterRamps::finish(const Ramp &p_ramp) {
	for (int i = 0; i < size_of(p_ramp); i++) {
		const SynthTarget &parameter = p_ramp.set->parameters[i];
		if (parameter.is_valid() && !(p_ramp.excluded & (1u << i))) {
			parameter.write_shared(p_ramp.to);
		}
	}
}

bool SynthParameterRamps::start(const std::shared_ptr<SynthParameterSet> &p_set, float p_value, int64_t p_frame, int64_t p_length) {
	if (p_length <= 0) {
		step(*p_set, p_value);
		return true;
	}
	int at = find(*p_set);
	if (at < 0 && count >= CAPACITY) {
		step(*p_set, p_value);
		return false;
	}

	float from[MAX_PARAMETERS] = {};
	float shared_from[MAX_PARAMETERS] = {};
	const int size = (int)p_set->parameters.size() < MAX_PARAMETERS ? (int)p_set->parameters.size() : MAX_PARAMETERS;
	for (int i = 0; i < size; i++) {
		const SynthTarget &parameter = p_set->parameters[i];
		if (!parameter.is_valid()) {
			continue;
		}
		from[i] = parameter.get();
		// A running ramp is taken over where it is on this frame, not where its
		// last block left the value. A note's own value is where that voice is,
		// until a new note there joins what the others do.
		shared_from[i] = parameter.value->shared;
		if (at >= 0 && i < size_of(ramps[at]) && !(ramps[at].excluded & (1u << i))) {
			shared_from[i] = value_at(ramps[at], ramps[at].shared_from[i], p_frame);
			if (!parameter.value->own) {
				from[i] = value_at(ramps[at], ramps[at].from[i], p_frame);
			}
		}
		parameter.drop_note();
	}

	if (count == 0) {
		origin = p_frame;
	}
	if (at < 0) {
		at = count++;
	}
	Ramp &ramp = ramps[at];
	ramp.set = p_set;
	for (int i = 0; i < MAX_PARAMETERS; i++) {
		ramp.from[i] = from[i];
		ramp.shared_from[i] = shared_from[i];
	}
	ramp.to = p_value;
	ramp.start = p_frame;
	ramp.length = p_length;
	ramp.excluded = 0;
	return true;
}

void SynthParameterRamps::step(const SynthParameterSet &p_set, float p_value) {
	cancel(p_set);
	for (const SynthTarget &parameter : p_set.parameters) {
		if (parameter.is_valid()) {
			parameter.drop_note();
			parameter.write_shared(p_value);
		}
	}
}

void SynthParameterRamps::cancel(const SynthParameterSet &p_set) {
	const int at = find(p_set);
	if (at >= 0) {
		remove(at);
	}
}

SynthParameterRamps::Master SynthParameterRamps::update(int64_t p_position) {
	bool moving = false;
	bool ended = false;
	const int64_t grid = p_position - (p_position - origin) % BLOCK;
	int i = 0;
	while (i < count) {
		const Ramp &ramp = ramps[i];
		const bool master = ramp.set->pool == 0;
		moving = moving || master;
		if (p_position - ramp.start >= ramp.length) {
			ended = ended || master;
			finish(ramp);
			remove(i);
			continue;
		}
		const int64_t frame = grid > ramp.start ? grid : ramp.start;
		float from = 0.0f;
		float value = 0.0f;
		bool known = false;
		for (int j = 0; j < size_of(ramp); j++) {
			const SynthTarget &parameter = ramp.set->parameters[j];
			if (!parameter.is_valid() || (ramp.excluded & (1u << j))) {
				continue;
			}
			// Voices mostly start from the same value: work it out once.
			if (!known || ramp.from[j] != from) {
				known = true;
				from = ramp.from[j];
				value = value_at(ramp, from, frame);
			}
			parameter.write_shared(value);
		}
		i++;
	}
	return ended ? MASTER_ENDED : (moving ? MASTER_MOVING : MASTER_STILL);
}

int64_t SynthParameterRamps::frames_until_change(int64_t p_position) const {
	int64_t frames = BLOCK - (p_position - origin) % BLOCK;
	for (int i = 0; i < count; i++) {
		const int64_t left = ramps[i].start + ramps[i].length - p_position;
		if (left > 0 && left < frames) {
			frames = left;
		}
	}
	return frames;
}

void SynthParameterRamps::note_started(uint64_t p_pool, int p_voice) {
	if (p_voice < 0 || p_voice >= MAX_PARAMETERS) {
		return;
	}
	for (int i = 0; i < count; i++) {
		if (ramps[i].set->pool == p_pool) {
			ramps[i].excluded &= ~(1u << p_voice);
			ramps[i].from[p_voice] = ramps[i].shared_from[p_voice];
		}
	}
}

void SynthParameterRamps::note_control(uint64_t p_pool, const SynthNoteValue *p_value) {
	for (int i = 0; i < count; i++) {
		if (ramps[i].set->pool != p_pool) {
			continue;
		}
		for (int j = 0; j < size_of(ramps[i]); j++) {
			if (ramps[i].set->parameters[j].value == p_value) {
				ramps[i].excluded |= 1u << j;
			}
		}
	}
}

void SynthParameterRamps::finish_all() {
	while (count > 0) {
		finish(ramps[count - 1]);
		remove(count - 1);
	}
}

void SynthParameterRamps::drop_master() {
	int i = 0;
	while (i < count) {
		if (ramps[i].set->pool == 0) {
			remove(i);
		} else {
			i++;
		}
	}
}

} // namespace godot
