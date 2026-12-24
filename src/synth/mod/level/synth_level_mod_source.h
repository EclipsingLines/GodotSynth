#ifndef SYNTH_LEVEL_MOD_SOURCE_H
#define SYNTH_LEVEL_MOD_SOURCE_H

#include "../../core/modulation_source.h"
#include <memory>

namespace godot {

class SynthLevelTap;

// Gives a parameter the loudness of the synth it belongs to, between min_value
// and max_value.
class SynthLevelModSource : public ModulationSource {
	GDCLASS(SynthLevelModSource, ModulationSource)

public:
	enum Follow {
		FOLLOW_LEVEL,
		FOLLOW_PEAK,
		FOLLOW_LOW,
		FOLLOW_MID,
		FOLLOW_HIGH,
	};

private:
	Follow follow = FOLLOW_LEVEL;
	float attack_ms = 5.0f;
	float release_ms = 150.0f;
	float sensitivity = 2.0f;
	float min_value = 0.0f;
	float max_value = 1.0f;
	// Set by bind(), in the copy a voice or a master chain plays; never copied.
	std::shared_ptr<SynthLevelTap> tap;
	int slot = -1;

	void unbind();

protected:
	static void _bind_methods();

public:
	// Main thread, before the audio thread can see this source.
	void bind(const std::shared_ptr<SynthLevelTap> &p_tap);

	virtual float get_value(const Ref<SynthNoteContext> &context) const override;
	// min_value, its value in silence: tail lengths are measured with it.
	virtual bool get_held_value(float &r_value) const override;
	virtual bool follows_sound() const override { return true; }
	// Read as the sound goes, never once per block.
	virtual bool needs_running_reads() const override { return true; }
	virtual Ref<ModulationSource> duplicate() const override;

	void set_follow(Follow p_follow);
	Follow get_follow() const { return follow; }
	void set_attack_ms(float p_ms);
	float get_attack_ms() const { return attack_ms; }
	void set_release_ms(float p_ms);
	float get_release_ms() const { return release_ms; }
	void set_sensitivity(float p_sensitivity);
	float get_sensitivity() const { return sensitivity; }
	void set_min_value(float p_min);
	float get_min_value() const { return min_value; }
	void set_max_value(float p_max);
	float get_max_value() const { return max_value; }
};

} // namespace godot

VARIANT_ENUM_CAST(SynthLevelModSource::Follow);

#endif // SYNTH_LEVEL_MOD_SOURCE_H
