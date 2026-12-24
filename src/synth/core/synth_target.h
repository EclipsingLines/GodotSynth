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

	// A note's own control.
	void set_for_note(float p_value) const {
		if (note_scoped) {
			value->set_note(clamp(p_value));
			if (mark != nullptr) {
				mark->set_note(1.0f);
			}
		} else {
			value->set(clamp(p_value));
		}
	}
	// A change for all voices, or a step of a ramp.
	void write_shared(float p_value) const {
		value->write_shared(clamp(p_value));
		if (mark != nullptr) {
			mark->write_shared(1.0f);
		}
	}
	// A change for all voices takes over from a note's own value. The
	// write_shared() that follows turns the mark on for every note.
	void drop_note() const { value->end_note(); }
};

} // namespace godot

#endif // SYNTH_TARGET_H
