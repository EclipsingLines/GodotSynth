#ifndef SYNTH_STEP_MOD_SOURCE_H
#define SYNTH_STEP_MOD_SOURCE_H

#include "../../core/modulation_source.h"
#include "../synth_mod_place.h"
#include <array>
#include <atomic>
#include <memory>

namespace godot {

// A step sequence on the note's own time.
class SynthStepModSource : public ModulationSource {
	GDCLASS(SynthStepModSource, ModulationSource)

public:
	static constexpr int MAX_STEPS = 32;

private:
	// The steps as the audio thread reads them: fixed size, plain stores.
	struct Steps {
		std::array<std::atomic<float>, MAX_STEPS> values{};
		std::atomic<int> count{ 0 };
	};

	std::shared_ptr<Steps> data = std::make_shared<Steps>();
	// False in a copy, which reads the steps of the source it was made from.
	bool owns_data = true;
	SynthNoteValue rate{ 8.0f }; // Steps per second
	SynthNoteValue glide{ 0.0f };
	bool loop = true;
	mutable SynthModPlace place;
	mutable bool over = false; // A sequence that does not loop is through

	bool ends_silent() const;

protected:
	static void _bind_methods();

public:
	// A new source is a gate, 1 and 0 in turn, so that it is heard.
	SynthStepModSource() {
		data->values[0].store(1.0f, std::memory_order_relaxed);
		data->count.store(2, std::memory_order_relaxed);
	}

	virtual float get_value(const Ref<SynthNoteContext> &context) const override;
	// A sequence that ends on 0 is played to its end after note-off.
	virtual bool is_release_finished() const override { return over || !ends_silent(); }
	virtual bool is_resting_at_zero() const override { return over; }
	virtual void reset() override;
	virtual Ref<ModulationSource> duplicate() const override;
	virtual bool find_field(const String &p_name, SynthSourceField &r_field) override;
	virtual String get_field_names() const override { return "rate, glide"; }
	virtual void end_note_values() override;
	virtual void own_tables() override { set_steps(get_steps()); }

	void set_steps(const PackedFloat32Array &p_steps);
	PackedFloat32Array get_steps() const;
	void set_rate(float p_rate);
	float get_rate() const { return rate.shared; }
	void set_glide(float p_glide);
	float get_glide() const { return glide.shared; }
	void set_loop(bool p_loop);
	bool get_loop() const { return loop; }
};

} // namespace godot

#endif // SYNTH_STEP_MOD_SOURCE_H
