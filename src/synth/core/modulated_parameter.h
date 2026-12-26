#pragma once
#include "modulation_source.h"
#include "synth_note_context.h"
#include "synth_note_value.h"
#include <godot_cpp/classes/resource.hpp>
#include <godot_cpp/variant/variant.hpp>

namespace godot {

// Enum for modulation types
enum ModulationType {
	MODULATION_ADDITIVE,
	MODULATION_MULTIPLICATIVE,
	MODULATION_ABSOLUTE,
	MODULATION_GATE
};

class ModulatedParameter : public Resource {
	GDCLASS(ModulatedParameter, Resource);

private:
	SynthNoteValue base_value{ 0.0f };
	SynthNoteValue mod_amount{ 0.0f };
	float mod_min = 0.0f;
	float mod_max = 1.0f;
	Ref<ModulationSource> mod_source;
	ModulationType mod_type = MODULATION_ADDITIVE;
	bool invert_mod = false;
	uint32_t changes = 0; // See get_changes()

protected:
	static void _bind_methods();

public:
	ModulatedParameter();
	~ModulatedParameter();

	// Main thread: emits `changed`.
	void set_base_value(float p_value);
	// Audio thread: the same without the signal. Emits and allocates nothing.
	void set_base_value_realtime(float p_value) { base_value.set(p_value); }
	float get_base_value() const;

	void set_mod_amount(float p_amount);
	float get_mod_amount() const;

	void set_mod_min(float p_min);
	float get_mod_min() const;

	void set_mod_max(float p_max);
	float get_mod_max() const;

	void set_mod_source(const Ref<ModulationSource> &p_source);
	Ref<ModulationSource> get_mod_source() const;

	void set_mod_type(ModulationType p_type);
	ModulationType get_mod_type() const;

	void set_invert_mod(bool p_invert);
	bool get_invert_mod() const;

	float get_value(const Ref<SynthNoteContext> &context) const;
	// The value get_value() returns when the source returns p_mod_value.
	float get_value_for(float p_mod_value) const;
	// For tail lengths: the base value, or what a macro holds the parameter at.
	float get_held_value() const;
	// Audio thread: the source without taking a reference.
	const ModulationSource *get_mod_source_ptr() const { return mod_source.ptr(); }

	// Audio thread: counts the changes a SynthTarget has made to the base value,
	// the amount or a field of the source.
	uint32_t get_changes() const { return changes; }
	void count_change() { changes++; }

	// The numbers themselves, for SynthTarget.
	SynthNoteValue *base_slot() { return &base_value; }
	SynthNoteValue *amount_slot() { return &mod_amount; }

	// Audio thread: drops the last note's own values and resets the modulation
	// source's state for a new note.
	void reset_mod_source() {
		end_note_values();
		if (mod_source.is_valid()) {
			mod_source->reset();
		}
	}
	// Only the last note's own values: the source runs on.
	void end_note_values() {
		base_value.end_note();
		mod_amount.end_note();
		if (mod_source.is_valid()) {
			mod_source->end_note_values();
		}
	}

	// Creates a deep copy of this modulated parameter
	Ref<ModulatedParameter> duplicate() const;
	// For scripts: shares nothing that can be edited with this one.
	Ref<ModulatedParameter> duplicate_apart() const;
};

} // namespace godot
