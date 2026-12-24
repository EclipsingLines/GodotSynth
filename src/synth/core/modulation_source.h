#pragma once
#include "synth_note_value.h"
#include <godot_cpp/classes/resource.hpp>

namespace godot {

class SynthNoteContext;

// A number of a source that can be set by name while it runs
// ("amplitude.source.attack"), with the range writes are held to.
struct SynthSourceField {
	SynthNoteValue *value = nullptr;
	SynthNoteValue *mark = nullptr; // See SynthTarget::mark
	float lo = 0.0f;
	float hi = 0.0f;
	bool next_note_only = false;
};

class ModulationSource : public Resource {
	GDCLASS(ModulationSource, Resource);

protected:
	static void _bind_methods();

public:
	ModulationSource() = default;
	virtual ~ModulationSource() = default;

	// Get the modulation value at the given context
	virtual float get_value(const Ref<SynthNoteContext> &context) const;

	// The next two are read by the engine when the source drives its amplitude,
	// after get_value(). Audio thread.

	// True when the source has nothing left to do after note-off. Only an
	// envelope has a release to wait for.
	virtual bool is_release_finished() const { return true; }
	// True when an envelope has finished at zero while the note is still held.
	virtual bool is_resting_at_zero() const { return false; }

	// Main thread: the field p_name, or false. get_field_names() lists them.
	virtual bool find_field(const String &p_name, SynthSourceField &r_field) { return false; }
	virtual String get_field_names() const { return String(); }
	// Audio thread: the last note's own field values end.
	virtual void end_note_values() {}

	// Audio thread: true, with the value in r_value, for a source that holds its
	// value while a sound rings on (a macro). Tail lengths are measured with it.
	virtual bool get_held_value(float &r_value) const { return false; }

	// Audio thread: true for a source that follows the synth's own sound. It can
	// still be high when the notes end, whatever get_held_value() says.
	virtual bool follows_sound() const { return false; }

	// Audio thread: true for a source whose value moves with the clock, so that a
	// parameter otherwise read once per block has to be read as the sound goes.
	virtual bool needs_running_reads() const { return false; }

	// Reset the modulation source state
	virtual void reset();

	// Create a duplicate of this modulation source
	virtual Ref<ModulationSource> duplicate() const = 0;
	// Main thread: a copy stops reading the tables of the source it came from.
	virtual void own_tables() {}
};

} // namespace godot
