#ifndef SYNTH_TUNING_H
#define SYNTH_TUNING_H

#include <godot_cpp/classes/resource.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <memory>
#include <mutex>
#include <vector>

namespace godot {

/**
 * @brief A tuning: which pitch each key of the keyboard has.
 *
 * Applied once, where a note is sent, on the thread that sends it: a MIDI key goes in, a
 * fractional MIDI note comes out. The audio thread never sees a tuning.
 *
 * Everything tune() reads is guarded by a mutex, so a tuning can be edited while another
 * thread sends notes with it.
 */
class SynthTuning : public Resource {
	GDCLASS(SynthTuning, Resource);

public:
	static constexpr int MAX_STEPS = 1024;

private:
	mutable std::mutex mutex;
	std::vector<double> cents;
	double period_cents = 1200.0;
	int root_note = 60;
	int reference_note = -1;
	double reference_hertz = 440.0;
	float amount = 1.0f;

	// The pitch of a whole key as a MIDI note, without reference and amount. Call locked.
	double key_pitch(int64_t p_key) const;
	static Ref<SynthTuning> make(const std::vector<double> &p_cents, double p_period, const String &p_root);

protected:
	static void _bind_methods();

public:
	void set_cents(const PackedFloat64Array &p_cents);
	PackedFloat64Array get_cents() const;
	void set_period_cents(double p_cents);
	double get_period_cents() const;
	void set_root_note(int p_note);
	int get_root_note() const;
	void set_reference_note(int p_note);
	int get_reference_note() const;
	void set_reference_hertz(double p_hertz);
	double get_reference_hertz() const;
	void set_amount(float p_amount);
	float get_amount() const;

	// The MIDI note, fractions included, at which the key p_note sounds.
	double tune(double p_note) const;
	// tune() for a note on its way to a synth: a negative note means "silent" there and stays,
	// and no other note becomes negative.
	float apply(float p_note) const;

	// The key of a root name ("C", "F#", "Bb3"; octave 4 by default, so "C" is 60), -1 for none.
	static int parse_root(const String &p_name);
	static Ref<SynthTuning> equal(int p_steps, const String &p_root = "C");
	static Ref<SynthTuning> just(const String &p_root = "C");
	static Ref<SynthTuning> pythagorean(const String &p_root = "C");
	static Ref<SynthTuning> meantone(const String &p_root = "C");
	static Ref<SynthTuning> werckmeister(const String &p_root = "C");
	// The tuning of a Scala .scl text, null with a warning for a broken one.
	static Ref<SynthTuning> from_scala(const String &p_text);
};

// The tuning of one player, shared with its playbacks.
struct SynthTuningSlot {
	std::mutex mutex;
	Ref<SynthTuning> tuning;

	void set(const Ref<SynthTuning> &p_tuning) {
		std::lock_guard<std::mutex> lock(mutex);
		tuning = p_tuning;
	}
	Ref<SynthTuning> get() {
		std::lock_guard<std::mutex> lock(mutex);
		return tuning;
	}
	float apply(float p_note) {
		const Ref<SynthTuning> current = get();
		return current.is_null() ? p_note : current->apply(p_note);
	}
};

} // namespace godot

#endif // SYNTH_TUNING_H
