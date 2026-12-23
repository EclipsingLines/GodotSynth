#include "synth_parameter_ramps.h"
#include <cmath>

namespace godot {

int SynthParameterRamps::size_of(const Ramp &p_ramp) {
	const int size = (int)p_ramp.set->parameters.size();
	return size < MAX_PARAMETERS ? size : MAX_PARAMETERS;
}

int SynthParameterRamps::find(const SynthParameterSet &p_set) const {
	const ModulatedParameter *key = p_set.key();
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

float SynthParameterRamps::value_at(const Ramp &p_ramp, int p_parameter, int64_t p_frame) {
	const int64_t done = p_frame - p_ramp.start;
	if (done >= p_ramp.length) {
		return p_ramp.to;
	}
	const double from = p_ramp.from[p_parameter];
	const double to = p_ramp.to;
	const double t = done > 0 ? (double)done / (double)p_ramp.length : 0.0;
	if (p_ramp.set->geometric && from > 0.0 && to > 0.0) {
		return (float)(from * std::pow(to / from, t));
	}
	return (float)(from + (to - from) * t);
}

void SynthParameterRamps::finish(const Ramp &p_ramp) {
	for (int i = 0; i < size_of(p_ramp); i++) {
		ModulatedParameter *parameter = p_ramp.set->parameters[i].ptr();
		if (parameter != nullptr && !(p_ramp.excluded & (1u << i))) {
			parameter->set_base_value_realtime(p_ramp.to);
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
	const int size = (int)p_set->parameters.size() < MAX_PARAMETERS ? (int)p_set->parameters.size() : MAX_PARAMETERS;
	for (int i = 0; i < size; i++) {
		const ModulatedParameter *parameter = p_set->parameters[i].ptr();
		if (parameter == nullptr) {
			continue;
		}
		from[i] = parameter->get_base_value();
		// A running ramp is taken over where it is on this frame, not where its
		// last block left the value.
		if (at >= 0 && i < size_of(ramps[at]) && !(ramps[at].excluded & (1u << i))) {
			from[i] = value_at(ramps[at], i, p_frame);
		}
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
	}
	ramp.to = p_value;
	ramp.start = p_frame;
	ramp.length = p_length;
	ramp.excluded = 0;
	return true;
}

void SynthParameterRamps::step(const SynthParameterSet &p_set, float p_value) {
	cancel(p_set);
	for (const Ref<ModulatedParameter> &parameter : p_set.parameters) {
		if (parameter.is_valid()) {
			parameter.ptr()->set_base_value_realtime(p_value);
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
			ModulatedParameter *parameter = ramp.set->parameters[j].ptr();
			if (parameter == nullptr || (ramp.excluded & (1u << j))) {
				continue;
			}
			// Voices mostly start from the same value: work it out once.
			if (!known || ramp.from[j] != from) {
				known = true;
				from = ramp.from[j];
				value = value_at(ramp, j, frame);
			}
			parameter->set_base_value_realtime(value);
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
		}
	}
}

void SynthParameterRamps::note_control(uint64_t p_pool, const ModulatedParameter *p_parameter) {
	for (int i = 0; i < count; i++) {
		if (ramps[i].set->pool != p_pool) {
			continue;
		}
		for (int j = 0; j < size_of(ramps[i]); j++) {
			if (ramps[i].set->parameters[j].ptr() == p_parameter) {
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
