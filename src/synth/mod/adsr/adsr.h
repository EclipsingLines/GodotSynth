#pragma once
#include "../../core/modulation_source.h"
#include "../../core/note_ending.h"
#include <algorithm>
#include <godot_cpp/classes/curve.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>

namespace godot {

class ADSR : public ModulationSource {
	GDCLASS(ADSR, ModulationSource);

public:
	virtual bool is_release_finished() const override { return current_stage == OFF; }
	virtual bool is_resting_at_zero() const override { return current_stage == SUSTAIN && used_sustain < NoteEnding::SILENT_AMPLITUDE; }
	virtual float get_release_time() const override { return release.value; }
	virtual float get_time_to_rest_at_zero() const override { return sustain_level.value < NoteEnding::SILENT_AMPLITUDE ? attack.value + decay.value : -1.0f; }

	virtual bool find_field(const String &p_name, SynthSourceField &r_field) override;
	virtual String get_field_names() const override { return "attack, decay, sustain, release, ring"; }
	virtual void end_note_values() override;
	// True once something set a time or level while playing, so that attack
	// plus decay no longer tells when the envelope is at rest.
	bool is_changed() const { return attack.is_changed() || decay.is_changed() || sustain_level.is_changed() || release.is_changed() || ring.is_changed(); }

	virtual Ref<ModulationSource> duplicate() const override {
		Ref<ADSR> dup;
		dup.instantiate();
		dup->set_attack(attack.shared);
		dup->set_decay(decay.shared);
		dup->set_sustain(sustain_level.shared);
		dup->set_release(release.shared);
		dup->ring.set(ring.shared);

		// Copy curve types
		dup->set_attack_type(attack_type);
		dup->set_decay_type(decay_type);
		dup->set_release_type(release_type);

		return dup;
	}

public:
	// The envelope stages.
	enum Stage {
		ATTACK,
		DECAY,
		SUSTAIN,
		RELEASE,
		OFF
	};

	// The envelope curve types.
	enum CurveType {
		LINEAR,
		EXPONENTIAL,
		LOGARITHMIC
	};

private:
	// ADSR parameters.
	SynthNoteValue attack;
	SynthNoteValue decay;
	SynthNoteValue sustain_level;
	SynthNoteValue release;
	// On: a note released during attack or decay finishes them first, so that
	// the decay is heard in full however short the note is.
	SynthNoteValue ring{ 0.0f };
	float total_time;
	float release_level;

	float default_sustain_time;

	// Curve type for each stage
	CurveType attack_type;
	CurveType decay_type;
	CurveType release_type;

	// State variables
	mutable float current_level;
	mutable Stage current_stage;
	mutable double stage_start_time; // Stores the note_time when the current stage began
	mutable float release_start_level; // Stores the level at the start of release
	mutable float stage_duration = 0.0f; // Of the running stage, as last read
	mutable float used_sustain = 0.0f; // Follows sustain_level without a step
	mutable double last_time = 0.0;

	// A time that changed under the running stage: the stage keeps the part it
	// has covered, so the level does not jump, and goes on at the new speed.
	// These two are out of line: they run only when something changed, and
	// get_value() runs on every sample of a modulated effect.
	_NO_INLINE_ void retime(float p_duration, double p_time) const;
	// The sustain level glides to a new value.
	_NO_INLINE_ void glide_sustain(double p_time) const;
	void enter(Stage p_stage, double p_time) const;

protected:
	static void _bind_methods();

public:
	ADSR();
	~ADSR();

	// Implement ModulationSource interface
	float get_value(const Ref<SynthNoteContext> &context) const override;
	void reset() override;

	// ADSR parameter setters/getters.
	void set_attack(float p_attack);
	float get_attack() const;

	void set_decay(float p_decay);
	float get_decay() const;

	void set_sustain(float p_sustain);
	float get_sustain() const;

	void set_release(float p_release);
	float get_release() const;

	// Curve type setters/getters
	void set_attack_type(CurveType p_type);
	CurveType get_attack_type() const;

	void set_decay_type(CurveType p_type);
	CurveType get_decay_type() const;

	void set_release_type(CurveType p_type);
	CurveType get_release_type() const;
};

} // namespace godot
VARIANT_ENUM_CAST(ADSR::Stage);
VARIANT_ENUM_CAST(ADSR::CurveType);
