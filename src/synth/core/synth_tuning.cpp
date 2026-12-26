#include "synth_tuning.h"
#include <cmath>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {

namespace {
constexpr double MAX_CENTS = 1000000.0;
// Far beyond any key; keeps the arithmetic finite for any input.
constexpr double MAX_NOTE = 1000000.0;
} // namespace

void SynthTuning::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_cents", "cents"), &SynthTuning::set_cents);
	ClassDB::bind_method(D_METHOD("get_cents"), &SynthTuning::get_cents);
	ClassDB::bind_method(D_METHOD("set_period_cents", "cents"), &SynthTuning::set_period_cents);
	ClassDB::bind_method(D_METHOD("get_period_cents"), &SynthTuning::get_period_cents);
	ClassDB::bind_method(D_METHOD("set_root_note", "note"), &SynthTuning::set_root_note);
	ClassDB::bind_method(D_METHOD("get_root_note"), &SynthTuning::get_root_note);
	ClassDB::bind_method(D_METHOD("set_reference_note", "note"), &SynthTuning::set_reference_note);
	ClassDB::bind_method(D_METHOD("get_reference_note"), &SynthTuning::get_reference_note);
	ClassDB::bind_method(D_METHOD("set_reference_hertz", "hertz"), &SynthTuning::set_reference_hertz);
	ClassDB::bind_method(D_METHOD("get_reference_hertz"), &SynthTuning::get_reference_hertz);
	ClassDB::bind_method(D_METHOD("set_amount", "amount"), &SynthTuning::set_amount);
	ClassDB::bind_method(D_METHOD("get_amount"), &SynthTuning::get_amount);
	ClassDB::bind_method(D_METHOD("tune", "note"), &SynthTuning::tune);

	ClassDB::bind_static_method("SynthTuning", D_METHOD("equal", "steps", "root"), &SynthTuning::equal, DEFVAL("C"));
	ClassDB::bind_static_method("SynthTuning", D_METHOD("just", "root"), &SynthTuning::just, DEFVAL("C"));
	ClassDB::bind_static_method("SynthTuning", D_METHOD("pythagorean", "root"), &SynthTuning::pythagorean, DEFVAL("C"));
	ClassDB::bind_static_method("SynthTuning", D_METHOD("meantone", "root"), &SynthTuning::meantone, DEFVAL("C"));
	ClassDB::bind_static_method("SynthTuning", D_METHOD("werckmeister", "root"), &SynthTuning::werckmeister, DEFVAL("C"));
	ClassDB::bind_static_method("SynthTuning", D_METHOD("from_scala", "text"), &SynthTuning::from_scala);

	ADD_PROPERTY(PropertyInfo(Variant::PACKED_FLOAT64_ARRAY, "cents"), "set_cents", "get_cents");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "period_cents", PROPERTY_HINT_RANGE, "1,2400,0.001,or_greater,suffix:cents"), "set_period_cents", "get_period_cents");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "root_note", PROPERTY_HINT_RANGE, "0,127,1"), "set_root_note", "get_root_note");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "reference_note", PROPERTY_HINT_RANGE, "-1,127,1"), "set_reference_note", "get_reference_note");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "reference_hertz", PROPERTY_HINT_RANGE, "20,2000,0.001,or_greater,suffix:Hz"), "set_reference_hertz", "get_reference_hertz");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "amount", PROPERTY_HINT_RANGE, "0,1,0.001"), "set_amount", "get_amount");
}

void SynthTuning::set_cents(const PackedFloat64Array &p_cents) {
	ERR_FAIL_COND_MSG(p_cents.size() > MAX_STEPS, "SynthTuning: at most 1024 steps.");
	std::vector<double> values;
	values.reserve(p_cents.size());
	for (int i = 0; i < p_cents.size(); i++) {
		const double value = p_cents[i];
		ERR_FAIL_COND_MSG(!Math::is_finite(value) || std::fabs(value) > MAX_CENTS, "SynthTuning: cents must be finite numbers within 1000000.");
		values.push_back(value);
	}
	{
		std::lock_guard<std::mutex> lock(mutex);
		cents.swap(values);
	}
	emit_changed();
}

PackedFloat64Array SynthTuning::get_cents() const {
	std::lock_guard<std::mutex> lock(mutex);
	PackedFloat64Array out;
	out.resize((int64_t)cents.size());
	for (size_t i = 0; i < cents.size(); i++) {
		out[(int64_t)i] = cents[i];
	}
	return out;
}

void SynthTuning::set_period_cents(double p_cents) {
	ERR_FAIL_COND_MSG(!Math::is_finite(p_cents) || p_cents <= 0.0 || p_cents > MAX_CENTS, "SynthTuning: period_cents must be above 0 and at most 1000000.");
	{
		std::lock_guard<std::mutex> lock(mutex);
		period_cents = p_cents;
	}
	emit_changed();
}

double SynthTuning::get_period_cents() const {
	std::lock_guard<std::mutex> lock(mutex);
	return period_cents;
}

void SynthTuning::set_root_note(int p_note) {
	{
		std::lock_guard<std::mutex> lock(mutex);
		root_note = CLAMP(p_note, -1000, 1000);
	}
	emit_changed();
}

int SynthTuning::get_root_note() const {
	std::lock_guard<std::mutex> lock(mutex);
	return root_note;
}

void SynthTuning::set_reference_note(int p_note) {
	{
		std::lock_guard<std::mutex> lock(mutex);
		reference_note = CLAMP(p_note, -1, 1000);
	}
	emit_changed();
}

int SynthTuning::get_reference_note() const {
	std::lock_guard<std::mutex> lock(mutex);
	return reference_note;
}

void SynthTuning::set_reference_hertz(double p_hertz) {
	ERR_FAIL_COND_MSG(!Math::is_finite(p_hertz) || p_hertz <= 0.0 || p_hertz > 100000.0, "SynthTuning: reference_hertz must be above 0 and at most 100000.");
	{
		std::lock_guard<std::mutex> lock(mutex);
		reference_hertz = p_hertz;
	}
	emit_changed();
}

double SynthTuning::get_reference_hertz() const {
	std::lock_guard<std::mutex> lock(mutex);
	return reference_hertz;
}

void SynthTuning::set_amount(float p_amount) {
	ERR_FAIL_COND_MSG(!Math::is_finite(p_amount), "SynthTuning: amount must be a finite number.");
	{
		std::lock_guard<std::mutex> lock(mutex);
		amount = CLAMP(p_amount, 0.0f, 1.0f);
	}
	emit_changed();
}

float SynthTuning::get_amount() const {
	std::lock_guard<std::mutex> lock(mutex);
	return amount;
}

double SynthTuning::key_pitch(int64_t p_key) const {
	const int64_t size = (int64_t)cents.size();
	if (size == 0) {
		return (double)p_key; // Equal temperament
	}
	const int64_t step = p_key - root_note;
	int64_t periods = step / size;
	if (step % size < 0) {
		periods--;
	}
	return root_note + ((double)periods * period_cents + cents[(size_t)(step - periods * size)]) / 100.0;
}

double SynthTuning::tune(double p_note) const {
	std::lock_guard<std::mutex> lock(mutex);
	if (!Math::is_finite(p_note)) {
		return root_note;
	}
	if ((cents.empty() && reference_note < 0) || amount <= 0.0f) {
		return p_note;
	}
	const double note = CLAMP(p_note, -MAX_NOTE, MAX_NOTE);
	const double low = std::floor(note);
	const double fraction = note - low;
	double pitch = key_pitch((int64_t)low);
	if (fraction > 0.0) {
		pitch += (key_pitch((int64_t)low + 1) - pitch) * fraction;
	}
	if (reference_note >= 0) {
		pitch += 69.0 + 12.0 * std::log2(reference_hertz / 440.0) - key_pitch(reference_note);
	}
	return note + (pitch - note) * (double)amount;
}

float SynthTuning::apply(float p_note) const {
	if (!(p_note >= 0.0f) || !Math::is_finite(p_note)) {
		return p_note;
	}
	return (float)MAX(0.0, tune(p_note));
}

int SynthTuning::parse_root(const String &p_name) {
	static const int SEMITONES[7] = { 9, 11, 0, 2, 4, 5, 7 }; // A to G
	const String name = p_name.strip_edges();
	if (name.is_empty()) {
		return -1;
	}
	const char32_t letter = name.to_upper()[0];
	if (letter < 'A' || letter > 'G') {
		return -1;
	}
	int semitone = SEMITONES[letter - 'A'];
	int at = 1;
	while (at < name.length() && (name[at] == '#' || name[at] == 's' || name[at] == 'b')) {
		semitone += name[at] == 'b' ? -1 : 1;
		at++;
	}
	int octave = 4;
	if (at < name.length()) {
		const String rest = name.substr(at);
		if (rest.length() > 1 || rest[0] < '0' || rest[0] > '9') {
			return -1;
		}
		octave = rest[0] - '0';
	}
	const int key = (octave + 1) * 12 + semitone;
	return key >= 0 && key <= 127 ? key : -1;
}

Ref<SynthTuning> SynthTuning::make(const std::vector<double> &p_cents, double p_period, const String &p_root) {
	const int root = parse_root(p_root);
	ERR_FAIL_COND_V_MSG(root < 0, Ref<SynthTuning>(), "SynthTuning: '" + p_root + "' is not a root (C, F#, Bb3, ...).");
	Ref<SynthTuning> out;
	out.instantiate();
	out->cents = p_cents;
	out->period_cents = p_period;
	out->root_note = root;
	return out;
}

Ref<SynthTuning> SynthTuning::equal(int p_steps, const String &p_root) {
	ERR_FAIL_COND_V_MSG(p_steps < 1 || p_steps > MAX_STEPS, Ref<SynthTuning>(), "SynthTuning: equal() takes 1 to 1024 steps.");
	std::vector<double> steps;
	for (int i = 0; i < p_steps; i++) {
		steps.push_back(1200.0 * i / p_steps);
	}
	return make(steps, 1200.0, p_root);
}

Ref<SynthTuning> SynthTuning::just(const String &p_root) {
	static const int RATIOS[12][2] = { { 1, 1 }, { 16, 15 }, { 9, 8 }, { 6, 5 }, { 5, 4 }, { 4, 3 }, { 45, 32 }, { 3, 2 }, { 8, 5 }, { 5, 3 }, { 9, 5 }, { 15, 8 } };
	std::vector<double> steps;
	for (const auto &ratio : RATIOS) {
		steps.push_back(1200.0 * std::log2((double)ratio[0] / ratio[1]));
	}
	return make(steps, 1200.0, p_root);
}

// Twelve steps from one fifth: the chain runs from three fifths below the root's (Eb) to eight
// above (G#), for a root of C.
static std::vector<double> chain_of_fifths(double p_fifth) {
	std::vector<double> steps(12);
	for (int fifths = -3; fifths <= 8; fifths++) {
		const int step = ((fifths * 7) % 12 + 12) % 12;
		double value = std::fmod(fifths * p_fifth, 1200.0);
		steps[step] = value < 0.0 ? value + 1200.0 : value;
	}
	return steps;
}

Ref<SynthTuning> SynthTuning::pythagorean(const String &p_root) {
	return make(chain_of_fifths(1200.0 * std::log2(1.5)), 1200.0, p_root);
}

Ref<SynthTuning> SynthTuning::meantone(const String &p_root) {
	// A quarter of the syntonic comma off every fifth: four of them make a pure major third.
	return make(chain_of_fifths(1200.0 * std::log2(5.0) / 4.0), 1200.0, p_root);
}

Ref<SynthTuning> SynthTuning::werckmeister(const String &p_root) {
	static const double CENTS[12] = { 0.0, 90.225, 192.18, 294.135, 390.225, 498.045, 588.27, 696.09, 792.18, 888.27, 996.09, 1092.18 };
	return make(std::vector<double>(CENTS, CENTS + 12), 1200.0, p_root);
}

// A pitch line's first word in cents; false when it is no pitch.
static bool scala_pitch(const String &p_word, double &r_cents) {
	if (p_word.contains(".")) {
		if (!p_word.is_valid_float()) {
			return false;
		}
		r_cents = p_word.to_float();
	} else {
		const PackedStringArray parts = p_word.split("/");
		if (parts.size() > 2) {
			return false;
		}
		double values[2] = { 1.0, 1.0 };
		for (int i = 0; i < parts.size(); i++) {
			if (!parts[i].is_valid_int()) {
				return false;
			}
			values[i] = parts[i].to_float();
			if (!(values[i] > 0.0)) {
				return false;
			}
		}
		r_cents = 1200.0 * std::log2(values[0] / values[1]);
	}
	return Math::is_finite(r_cents) && std::fabs(r_cents) <= MAX_CENTS;
}

#define SCALA_FAIL(m_line, m_what)                                                                        \
	{                                                                                                     \
		UtilityFunctions::push_warning("SynthTuning.from_scala(): line " + String::num_int64(m_line) + ": " + String(m_what)); \
		return Ref<SynthTuning>();                                                                        \
	}

Ref<SynthTuning> SynthTuning::from_scala(const String &p_text) {
	const PackedStringArray lines = p_text.replace("\r", "").split("\n");
	int header = 0; // Description, then count
	int count = 0;
	std::vector<double> values;
	for (int i = 0; i < lines.size(); i++) {
		if (lines[i].begins_with("!")) {
			continue;
		}
		const String line = lines[i].replace("\t", " ").strip_edges();
		if (header == 0) {
			header++; // The description may be empty
			continue;
		}
		if (line.is_empty()) {
			continue;
		}
		const String word = line.get_slice(" ", 0);
		if (header == 1) {
			if (!word.is_valid_int() || word.to_int() < 0 || word.to_int() > MAX_STEPS) {
				SCALA_FAIL(i + 1, "expected the number of notes, 0 to 1024, not '" + word + "'");
			}
			count = (int)word.to_int();
			header++;
			if (count == 0) {
				break;
			}
			continue;
		}
		double value = 0.0;
		if (!scala_pitch(word, value)) {
			SCALA_FAIL(i + 1, "'" + word + "' is not a pitch: cents have a point (701.955), ratios are positive (3/2, 2)");
		}
		values.push_back(value);
		if ((int)values.size() == count) {
			break; // What follows the scale is ignored, as the format says
		}
	}
	if (header < 2 || (int)values.size() != count) {
		SCALA_FAIL(lines.size(), "the file announces " + String::num_int64(count) + " pitches and has " + String::num_int64((int64_t)values.size()));
	}
	if (count == 0) {
		// Only 1/1 and no interval to repeat by: equal temperament.
		return make(values, 1200.0, "C");
	}
	const double period = values.back();
	if (!(period > 0.0)) {
		SCALA_FAIL(lines.size(), "the last pitch is the period and must be above 1/1");
	}
	values.pop_back();
	values.insert(values.begin(), 0.0);
	return make(values, period, "C");
}

} // namespace godot
