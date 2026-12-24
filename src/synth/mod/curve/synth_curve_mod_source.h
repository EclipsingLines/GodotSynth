#ifndef SYNTH_CURVE_MOD_SOURCE_H
#define SYNTH_CURVE_MOD_SOURCE_H

#include "../../core/modulation_source.h"
#include "../synth_mod_place.h"
#include <array>
#include <atomic>
#include <godot_cpp/classes/curve.hpp>
#include <memory>

namespace godot {

// A drawn envelope: the curve's x domain takes `duration` seconds of note time.
class SynthCurveModSource : public ModulationSource {
	GDCLASS(SynthCurveModSource, ModulationSource)

private:
	static constexpr int SEGMENTS = 1024;
	// The curve as the audio thread reads it. Fixed size and never replaced
	// under a reader: the main thread only stores new numbers in it.
	using Table = std::array<std::atomic<float>, SEGMENTS + 1>;

	Ref<Curve> curve;
	SynthNoteValue duration{ 1.0f };
	bool loop = false;
	std::shared_ptr<Table> table;
	// False in a copy, which reads the table of the source it was made from.
	bool owns_table = true;
	mutable SynthModPlace place;
	mutable bool over = false; // A curve that does not loop is through

	void bake();
	bool ends_silent() const;

protected:
	static void _bind_methods();

public:
	SynthCurveModSource();

	virtual float get_value(const Ref<SynthNoteContext> &context) const override;
	// A curve that falls silent by itself is played to its end after note-off.
	virtual bool is_release_finished() const override { return over || !ends_silent(); }
	virtual bool is_resting_at_zero() const override { return over; }
	virtual void reset() override;
	virtual Ref<ModulationSource> duplicate() const override;
	virtual bool find_field(const String &p_name, SynthSourceField &r_field) override;
	virtual String get_field_names() const override { return "duration"; }
	virtual void end_note_values() override { duration.end_note(); }
	virtual void own_tables() override { set_curve(curve); }

	void set_curve(const Ref<Curve> &p_curve);
	Ref<Curve> get_curve() const { return curve; }
	void set_duration(float p_duration);
	float get_duration() const { return duration.shared; }
	void set_loop(bool p_loop);
	bool get_loop() const { return loop; }
};

} // namespace godot

#endif // SYNTH_CURVE_MOD_SOURCE_H
