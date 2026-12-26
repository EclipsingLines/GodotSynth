#pragma once
#include "../../core/modulation_source.h"
#include "../../core/synth_note_context.h"

namespace godot {

// The mapping of ArticulationModSource and SynthExpressionModSource, that of
// VelocityModSource too. Not clamped: at the default range the input comes
// through as it is, whatever the script sets. Bipolar: an input of 0 gives
// p_min, 0.5 gives 0 and 1 gives p_max.
inline float synth_map_note_value(float p_input, float p_min, float p_max, bool p_bipolar) {
	if (p_bipolar) {
		if (p_input <= 0.5f) {
			return p_min + (0.0f - p_min) * (p_input / 0.5f);
		}
		return p_max * ((p_input - 0.5f) / 0.5f);
	}
	return p_min + (p_max - p_min) * p_input;
}

class ArticulationModSource : public ModulationSource {
	GDCLASS(ArticulationModSource, ModulationSource);

private:
	SynthNoteValue min_value;
	SynthNoteValue max_value;
	bool bipolar;

public:
	ArticulationModSource();
	~ArticulationModSource();

	// Get the articulation value from the note context
	// Something outside the note moves it (see ModulationSource).
	virtual bool needs_running_reads() const override { return true; }
	float get_value(const Ref<SynthNoteContext> &context) const override;
	// Reset is not needed for velocity (it's stateless)
	virtual void reset() override;
	// Create a duplicate of this modulation source
	bool find_field(const String &p_name, SynthSourceField &r_field) override;
	String get_field_names() const override { return "min_value, max_value"; }
	void end_note_values() override;
	virtual Ref<ModulationSource> duplicate() const override;

	// Setters and getters
	void set_min_value(float p_min);
	float get_min_value() const;

	void set_max_value(float p_max);
	float get_max_value() const;

	void set_bipolar(bool p_bipolar);
	bool get_bipolar() const;

protected:
	static void _bind_methods();
};
} //namespace godot