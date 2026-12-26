#ifndef SYNTH_EXPRESSION_MOD_SOURCE_H
#define SYNTH_EXPRESSION_MOD_SOURCE_H

#include "../../core/modulation_source.h"
#include "../../core/synth_note_context.h"

namespace godot {

// Maps one of a note's expression slots to a range.
class SynthExpressionModSource : public ModulationSource {
	GDCLASS(SynthExpressionModSource, ModulationSource);

private:
	int slot = 1;
	SynthNoteValue min_value{ 0.0f };
	SynthNoteValue max_value{ 1.0f };
	bool bipolar = false;

protected:
	static void _bind_methods();

public:
	// Something outside the note moves it (see ModulationSource).
	virtual bool needs_running_reads() const override { return true; }
	float get_value(const Ref<SynthNoteContext> &context) const override;
	bool find_field(const String &p_name, SynthSourceField &r_field) override;
	String get_field_names() const override { return "min_value, max_value"; }
	void end_note_values() override;
	virtual Ref<ModulationSource> duplicate() const override;

	void set_slot(int p_slot);
	int get_slot() const { return slot; }
	void set_min_value(float p_min) { min_value.set(p_min); }
	float get_min_value() const { return min_value.shared; }
	void set_max_value(float p_max) { max_value.set(p_max); }
	float get_max_value() const { return max_value.shared; }
	void set_bipolar(bool p_bipolar) { bipolar = p_bipolar; }
	bool get_bipolar() const { return bipolar; }
};

} // namespace godot

#endif // SYNTH_EXPRESSION_MOD_SOURCE_H
