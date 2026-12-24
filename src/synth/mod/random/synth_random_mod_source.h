#ifndef SYNTH_RANDOM_MOD_SOURCE_H
#define SYNTH_RANDOM_MOD_SOURCE_H

#include "../../core/modulation_source.h"
#include "../synth_mod_place.h"

namespace godot {

// Random values between min_value and max_value, worked out from the seed, the
// note and the value's number: no state, so a render can be repeated.
class SynthRandomModSource : public ModulationSource {
	GDCLASS(SynthRandomModSource, ModulationSource)

private:
	SynthNoteValue rate{ 0.0f }; // Values per second; 0 is one per note
	SynthNoteValue min_value{ 0.0f };
	SynthNoteValue max_value{ 1.0f };
	bool smooth = false;
	int64_t seed = 0;
	mutable SynthModPlace place;

protected:
	static void _bind_methods();

public:
	virtual float get_value(const Ref<SynthNoteContext> &context) const override;
	virtual void reset() override { place.reset(); }
	virtual Ref<ModulationSource> duplicate() const override;
	virtual bool find_field(const String &p_name, SynthSourceField &r_field) override;
	virtual String get_field_names() const override { return "rate, min_value, max_value"; }
	virtual void end_note_values() override;

	void set_rate(float p_rate);
	float get_rate() const { return rate.shared; }
	void set_smooth(bool p_smooth);
	bool get_smooth() const { return smooth; }
	void set_min_value(float p_min);
	float get_min_value() const { return min_value.shared; }
	void set_max_value(float p_max);
	float get_max_value() const { return max_value.shared; }
	void set_seed(int64_t p_seed);
	int64_t get_seed() const { return seed; }
};

} // namespace godot

#endif // SYNTH_RANDOM_MOD_SOURCE_H
