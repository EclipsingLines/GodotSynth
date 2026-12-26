#ifndef SYNTH_TARGET_H
#define SYNTH_TARGET_H

#include "modulated_parameter.h"
#include "modulation_source.h"
#include "synth_note_value.h"
#include <cfloat>
#include <memory>

namespace godot {

/**
 * @brief What a control name stands for on one voice: a parameter's base value,
 * the amount of its modulation, a field of its modulation source, or the pan.
 *
 * Resolved by name on the main thread. The audio thread only reads and writes
 * numbers through it: no allocation, lock or string work. It holds references to
 * what it points into, and is never destroyed on the audio thread.
 */
struct SynthTarget {
	Ref<ModulatedParameter> parameter; // Keeps a base value or amount alive
	Ref<ModulationSource> source; // Keeps a source field alive
	std::shared_ptr<SynthNoteValue> pan; // Keeps a voice's pan alive
	SynthNoteValue *value = nullptr;
	// A switch that any write of the value also turns on ("ring").
	SynthNoteValue *mark = nullptr;
	// The same number on the right side of a stereo voice's effect: written with
	// every write of `value`, never read.
	Ref<ModulatedParameter> twin_parameter;
	Ref<ModulationSource> twin_source;
	SynthNoteValue *twin = nullptr;
	SynthNoteValue *twin_mark = nullptr;
	float lo = -FLT_MAX;
	float hi = FLT_MAX;
	// A note's own control ends with the note. Without this it stays on the
	// voice until something sets it again, as base values always have.
	bool note_scoped = false;
	// Read when a note starts only, so not for the master chain.
	bool next_note_only = false;

	bool is_valid() const { return value != nullptr; }
	float get() const { return value->value; }
	float clamp(float p_value) const { return p_value < lo ? lo : (p_value > hi ? hi : p_value); }

	void add_twin(const SynthTarget &p_right) {
		twin_parameter = p_right.parameter;
		twin_source = p_right.source;
		twin = p_right.value;
		twin_mark = p_right.mark;
	}

	// A note's own control.
	void set_for_note(float p_value) const {
		count(clamp(p_value) != value->value);
		set_one(value, mark, p_value);
		if (twin != nullptr) {
			set_one(twin, twin_mark, p_value);
		}
	}
	// The parameter's base value, for all voices, with its signal.
	void set_base(float p_value) const {
		parameter->set_base_value(p_value);
		if (twin_parameter.is_valid()) {
			twin_parameter->set_base_value(p_value);
		}
	}
	// A change for all voices, or a step of a ramp.
	void write_shared(float p_value) const {
		count(clamp(p_value) != value->shared);
		value->write_shared(clamp(p_value));
		if (mark != nullptr) {
			mark->write_shared(1.0f);
		}
		if (twin != nullptr) {
			twin->write_shared(clamp(p_value));
		}
		if (twin_mark != nullptr) {
			twin_mark->write_shared(1.0f);
		}
	}
	// A change for all voices takes over from a note's own value. The
	// write_shared() that follows turns the mark on for every note.
	void drop_note() const {
		count(value->value != value->shared);
		value->end_note();
		if (twin != nullptr) {
			twin->end_note();
		}
	}

private:
	// Only a new value counts: an event that changes nothing is not to be heard.
	void count(bool p_changed) const {
		if (p_changed && parameter.is_valid()) {
			parameter->count_change();
		}
	}
	void set_one(SynthNoteValue *p_value, SynthNoteValue *p_mark, float p_to) const {
		if (note_scoped) {
			p_value->set_note(clamp(p_to));
			if (p_mark != nullptr) {
				p_mark->set_note(1.0f);
			}
		} else {
			p_value->set(clamp(p_to));
		}
	}
};

} // namespace godot

#endif // SYNTH_TARGET_H
