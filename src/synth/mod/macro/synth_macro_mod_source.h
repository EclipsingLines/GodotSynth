#ifndef SYNTH_MACRO_MOD_SOURCE_H
#define SYNTH_MACRO_MOD_SOURCE_H

#include "../../core/modulation_source.h"
#include <memory>

namespace godot {

class SynthMacroBlock;

// Gives a parameter the value of a macro, shaped between min_value and max_value.
class SynthMacroModSource : public ModulationSource {
	GDCLASS(SynthMacroModSource, ModulationSource)

private:
	String macro;
	float min_value = 0.0f;
	float max_value = 1.0f;
	float curve = 1.0f;
	// Set by bind(), in the copy a voice or a master chain plays; never copied.
	std::shared_ptr<SynthMacroBlock> block;
	int slot = -1;

	float shape(float p_value) const;

protected:
	static void _bind_methods();

public:
	// Main thread, before the audio thread can see this source.
	void bind(const std::shared_ptr<SynthMacroBlock> &p_block);

	// Something outside the note moves it (see ModulationSource).
	virtual bool needs_running_reads() const override { return true; }
	virtual float get_value(const Ref<SynthNoteContext> &context) const override;
	virtual bool get_held_value(float &r_value) const override;
	virtual Ref<ModulationSource> duplicate() const override;

	void set_macro(const String &p_macro);
	String get_macro() const { return macro; }
	void set_min_value(float p_min);
	float get_min_value() const { return min_value; }
	void set_max_value(float p_max);
	float get_max_value() const { return max_value; }
	void set_curve(float p_curve);
	float get_curve() const { return curve; }
};

} // namespace godot

#endif // SYNTH_MACRO_MOD_SOURCE_H
