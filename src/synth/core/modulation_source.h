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

	// The next three are read by the engine when the source drives its amplitude,
	// after get_value(). Audio thread.

	// True when the source has nothing left to do after note-off. Only an
	// envelope has a release to wait for.
	virtual bool is_release_finished() const { return true; }
	// True when an envelope has finished at zero while the note is still held.
	virtual bool is_resting_at_zero() const { return false; }
	// Seconds from note-on until a held note is at rest at zero; negative if never.
	virtual float get_time_to_rest_at_zero() const { return -1.0f; }
	// Seconds an envelope takes from note-off until its release is finished.
	// SynthOfflineMixer asks, to see which voices only ring out.
	virtual float get_release_time() const { return 0.0f; }

	// Main thread: the field p_name, or false. get_field_names() lists them.
	virtual bool find_field(const String &p_name, SynthSourceField &r_field) { return false; }
	virtual String get_field_names() const { return String(); }
	// Audio thread: the last note's own field values end.
	virtual void end_note_values() {}

	// Reset the modulation source state
	virtual void reset();

	// Create a duplicate of this modulation source
	virtual Ref<ModulationSource> duplicate() const = 0;
};

} // namespace godot
