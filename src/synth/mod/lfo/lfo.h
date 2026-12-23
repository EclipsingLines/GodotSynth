#pragma once
#include "../../core/modulation_source.h"
#include "../../core/wave_helper.h"
#include <godot_cpp/core/class_db.hpp>

namespace godot {

class LFO : public ModulationSource {
	GDCLASS(LFO, ModulationSource);

public:
	virtual Ref<ModulationSource> duplicate() const override {
		Ref<LFO> dup;
		dup.instantiate();
		dup->set_rate(rate.shared);
		dup->set_wave_type(wave_type);
		dup->set_amplitude(amplitude.shared);
		dup->set_phase_offset(phase_offset.shared);
		dup->set_pulse_width(pulse_width.shared);
		return dup;
	}

private:
	SynthNoteValue rate; // Frequency in Hz
	WaveHelper::WaveType wave_type;
	SynthNoteValue amplitude;
	SynthNoteValue phase_offset;
	double phase;
	SynthNoteValue pulse_width;
	// A rate that changes keeps the wave where it is: phase_shift makes up
	// for the difference. used_rate is negative before the first value.
	mutable float used_rate = -1.0f;
	mutable double phase_shift = 0.0;
	// Out of line: get_value() runs on every sample of a modulated effect.
	_NO_INLINE_ void follow_rate(double p_time) const;
	_NO_INLINE_ double shifted_phase(double p_time) const;

	// The wave at p_phase, always within -1 to 1
	float wave_value(float p_phase) const;

protected:
	static void _bind_methods();

public:
	LFO();
	~LFO();

	// Process the LFO at the given time (in seconds)
	float process(float time);

	// Implement ModulationSource interface
	float get_value(const Ref<SynthNoteContext> &context) const override;
	void reset() override;
	bool find_field(const String &p_name, SynthSourceField &r_field) override;
	String get_field_names() const override { return "rate, amplitude, phase_offset, pulse_width"; }
	void end_note_values() override;

	void set_pulse_width(float p_pulse_width);
	float get_pulse_width() const;

	// Parameter setters/getters
	void set_rate(float p_rate);
	float get_rate() const;

	void set_wave_type(WaveHelper::WaveType p_wave_type);
	WaveHelper::WaveType get_wave_type() const;

	void set_amplitude(float p_amplitude);
	float get_amplitude() const;

	void set_phase_offset(float p_phase_offset);
	float get_phase_offset() const;
};

} // namespace godot
