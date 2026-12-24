#ifndef NOTE_DURATION_MOD_SOURCE_H
#define NOTE_DURATION_MOD_SOURCE_H

#include "../../core/modulation_source.h"

namespace godot {

class NoteDurationModSource : public ModulationSource {
	GDCLASS(NoteDurationModSource, ModulationSource)

private:
	SynthNoteValue attack_time;
	SynthNoteValue max_time;
	SynthNoteValue min_value;
	SynthNoteValue max_value;
	bool invert;
	// The times of the running note; used_max < 0 before its first value.
	mutable float used_attack = 0.0f;
	mutable float used_max = -1.0f;

protected:
	static void _bind_methods();

public:
	NoteDurationModSource();
	~NoteDurationModSource();

	// Override the base class method to provide note duration modulation
	virtual float get_value(const Ref<SynthNoteContext> &context) const override;
	
	// Reset is not needed for note duration (it's stateless)
	virtual void reset() override;
	
	// Create a duplicate of this modulation source
	bool find_field(const String &p_name, SynthSourceField &r_field) override;
	String get_field_names() const override { return "min_value, max_value, attack_time, max_time"; }
	void end_note_values() override;
	virtual Ref<ModulationSource> duplicate() const override;

	// Setters and getters
	void set_attack_time(float p_time);
	float get_attack_time() const;
	
	void set_max_time(float p_time);
	float get_max_time() const;
	
	void set_min_value(float p_min);
	float get_min_value() const;
	
	void set_max_value(float p_max);
	float get_max_value() const;
	
	void set_invert(bool p_invert);
	bool get_invert() const;
};

} // namespace godot

#endif // NOTE_DURATION_MOD_SOURCE_H
