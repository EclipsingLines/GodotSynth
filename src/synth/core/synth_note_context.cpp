#include "synth_note_context.h"
#include "audio_synth_player.h"
#include "output_stage_report.h"
#include "synth_tuning.h"
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/object.hpp>
#include <algorithm>
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {

/**
 * Constructor for SynthNoteContext.
 * Initializes a new note context in the READY state.
 */
SynthNoteContext::SynthNoteContext() {
	is_note_triggered = false;
	note_state = NOTE_STATE_READY;
	has_active_tail = false;
}

/**
 * Destructor for SynthNoteContext.
 */
SynthNoteContext::~SynthNoteContext() {
}

void SynthNoteContext::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_absolute_time", "time"), &SynthNoteContext::set_absolute_time);
	ClassDB::bind_method(D_METHOD("get_absolute_time"), &SynthNoteContext::get_absolute_time);

	ClassDB::bind_method(D_METHOD("set_note_time", "time"), &SynthNoteContext::set_note_time);
	ClassDB::bind_method(D_METHOD("get_note_time"), &SynthNoteContext::get_note_time);
	ClassDB::bind_method(D_METHOD("get_beat_position"), &SynthNoteContext::get_beat_position);
	ClassDB::bind_method(D_METHOD("get_beats_since_note_on"), &SynthNoteContext::get_beats_since_note_on);

	ClassDB::bind_method(D_METHOD("set_note", "note"), &SynthNoteContext::set_note);
	ClassDB::bind_method(D_METHOD("get_note"), &SynthNoteContext::get_note);
	ClassDB::bind_method(D_METHOD("get_sounding_note"), &SynthNoteContext::get_sounding_note);

	ClassDB::bind_method(D_METHOD("set_velocity", "velocity"), &SynthNoteContext::set_velocity);
	ClassDB::bind_method(D_METHOD("get_velocity"), &SynthNoteContext::get_velocity);

	ClassDB::bind_method(D_METHOD("set_articulation", "articulation"), &SynthNoteContext::set_articulation);
	ClassDB::bind_method(D_METHOD("get_articulation"), &SynthNoteContext::get_articulation);

	ClassDB::bind_method(D_METHOD("bend", "semitones", "seconds"), &SynthNoteContext::bend, DEFVAL(0.0));
	ClassDB::bind_method(D_METHOD("express", "slot", "value", "seconds"), &SynthNoteContext::express, DEFVAL(0.0));
	ClassDB::bind_method(D_METHOD("get_bend"), &SynthNoteContext::get_bend);
	ClassDB::bind_method(D_METHOD("get_expression", "slot"), &SynthNoteContext::get_expression);

	ClassDB::bind_method(D_METHOD("set_note_active", "on"), &SynthNoteContext::set_note_active);
	ClassDB::bind_method(D_METHOD("is_note_on"), &SynthNoteContext::get_is_key_down);
	ClassDB::bind_method(D_METHOD("is_note_triggered"), &SynthNoteContext::get_is_note_triggered);

	ClassDB::bind_method(D_METHOD("set_note_on_time", "time"), &SynthNoteContext::set_note_on_time);
	ClassDB::bind_method(D_METHOD("get_note_on_time"), &SynthNoteContext::get_note_on_time);

	ClassDB::bind_method(D_METHOD("set_note_off_time", "time"), &SynthNoteContext::set_note_off_time);
	ClassDB::bind_method(D_METHOD("get_note_off_time"), &SynthNoteContext::get_reported_note_off_time);

	ClassDB::bind_method(D_METHOD("note_on", "note", "velocity"), &SynthNoteContext::note_on_key);
	ClassDB::bind_method(D_METHOD("note_off", "note_off_time"), &SynthNoteContext::note_off);
	ClassDB::bind_method(D_METHOD("note_on_deferred", "note", "velocity"), &SynthNoteContext::note_on_deferred);
	ClassDB::bind_method(D_METHOD("note_off_deferred"), &SynthNoteContext::note_off_deferred);
	ClassDB::bind_method(D_METHOD("update_time", "absolute_time"), &SynthNoteContext::update_time);

	// New release state methods
	ClassDB::bind_method(D_METHOD("start_release", "time"), &SynthNoteContext::start_release);
	ClassDB::bind_method(D_METHOD("update_amplitude", "amplitude"), &SynthNoteContext::update_amplitude);
	ClassDB::bind_method(D_METHOD("is_releasing"), &SynthNoteContext::get_reported_releasing);
	ClassDB::bind_method(D_METHOD("is_fully_released"), &SynthNoteContext::is_fully_released);
	ClassDB::bind_method(D_METHOD("reset_release_state"), &SynthNoteContext::reset_release_state);

	// State management methods
	ClassDB::bind_method(D_METHOD("set_note_state", "state"), &SynthNoteContext::set_note_state);
	ClassDB::bind_method(D_METHOD("get_note_state"), &SynthNoteContext::get_reported_state);
	ClassDB::bind_method(D_METHOD("get_note_state_name"), &SynthNoteContext::get_note_state_name);
	ClassDB::bind_method(D_METHOD("is_note_ready"), &SynthNoteContext::is_note_ready);
	ClassDB::bind_method(D_METHOD("is_note_active_state"), &SynthNoteContext::is_note_active_state);
	ClassDB::bind_method(D_METHOD("is_note_releasing"), &SynthNoteContext::is_note_releasing);
	ClassDB::bind_method(D_METHOD("is_note_released"), &SynthNoteContext::is_note_released);
	ClassDB::bind_method(D_METHOD("is_note_finished"), &SynthNoteContext::is_note_finished);
	ClassDB::bind_method(D_METHOD("set_has_active_tail", "has_tail"), &SynthNoteContext::set_has_active_tail);
	ClassDB::bind_method(D_METHOD("get_has_active_tail"), &SynthNoteContext::get_has_active_tail);

	BIND_ENUM_CONSTANT(NOTE_STATE_READY);
	BIND_ENUM_CONSTANT(NOTE_STATE_ACTIVE);
	BIND_ENUM_CONSTANT(NOTE_STATE_RELEASING);
	BIND_ENUM_CONSTANT(NOTE_STATE_RELEASED);
	BIND_ENUM_CONSTANT(NOTE_STATE_FINISHED);

	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "absolute_time"), "set_absolute_time", "get_absolute_time");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "note_time"), "set_note_time", "get_note_time");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "note"), "set_note", "get_note");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "velocity"), "set_velocity", "get_velocity");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "articulation"), "set_articulation", "get_articulation");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "note_active"), "set_note_active", "is_note_on");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "note_on_time"), "set_note_on_time", "get_note_on_time");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "note_off_time"), "set_note_off_time", "get_note_off_time");
}

void SynthNoteContext::set_voice_id(const int64_t p_voice_id) {
	voice_id = p_voice_id;
}
int64_t SynthNoteContext::get_voice_id() const {
	return voice_id;
}

void SynthNoteContext::set_absolute_time(double p_time) {
	absolute_time = p_time;
}

double SynthNoteContext::get_absolute_time() const {
	return absolute_time;
}

void SynthNoteContext::set_release_level(float p_release_level) {
	release_level = p_release_level;
}

float SynthNoteContext::get_release_level() const {
	return release_level;
}

void SynthNoteContext::set_note_time(double p_time) {
	note_time = p_time;
}

double SynthNoteContext::get_note_time() const {
	return note_time;
}

void SynthNoteContext::set_note(float p_note) {
	note = p_note;
}

float SynthNoteContext::get_note() const {
	return note;
}

void SynthNoteContext::set_velocity(float p_velocity) {
	velocity = p_velocity;
}

float SynthNoteContext::get_velocity() const {
	return velocity;
}

void SynthNoteContext::set_articulation(float p_articulation) {
	articulation = p_articulation;
}

float SynthNoteContext::get_articulation() const {
	return articulation;
}

float SynthNoteContext::get_expression(int p_slot) const {
	ERR_FAIL_INDEX_V_MSG(p_slot, EXPRESSION_SLOTS, 0.0f, "SynthNoteContext: expression slots are 0 to 3.");
	if (p_slot == 0) {
		return articulation;
	}
	return are_values_stale() ? 0.0f : expression[p_slot - 1];
}

void SynthNoteContext::bend(float p_semitones, float p_seconds) {
	send_to_lane(BEND_LANE, p_semitones, p_seconds);
}

void SynthNoteContext::express(int p_slot, float p_value, float p_seconds) {
	ERR_FAIL_INDEX_MSG(p_slot, EXPRESSION_SLOTS, "SynthNoteContext: expression slots are 0 to 3.");
	send_to_lane(p_slot, p_value, p_seconds);
}

void SynthNoteContext::send_to_lane(int p_lane, float p_value, float p_seconds) {
	if (OutputStage::reject_non_finite(p_value, p_lane == BEND_LANE ? "semitones" : "value") || OutputStage::reject_non_finite(p_seconds, "seconds")) {
		return;
	}
	AudioSynthPlayer *player = player_id == 0 ? nullptr : Object::cast_to<AudioSynthPlayer>(ObjectDB::get_instance(player_id));
	if (player == nullptr) {
		// No clock to ramp on: as note_on_deferred(), it acts at once.
		start_note_ramp(p_lane, p_value, 0, 0, get_starts_asked());
		return;
	}
	const double frames = CLAMP((double)p_seconds * player->get_synth_sample_rate(), 0.0, (double)INT32_MAX);
	if (p_lane == BEND_LANE) {
		player->schedule_note_bend(Ref<SynthNoteContext>(this), p_value, -1, (int64_t)Math::round(frames));
	} else {
		player->schedule_note_expression(Ref<SynthNoteContext>(this), p_lane, p_value, -1, (int64_t)Math::round(frames));
	}
}

void SynthNoteContext::clear_note_values(uint32_t p_number) {
	bend_semitones = 0.0f;
	std::fill(expression, expression + EXPRESSION_SLOTS - 1, 0.0f);
	running_ramps = 0;
	values_of = p_number;
}

void SynthNoteContext::copy_note_values(const SynthNoteContext &p_note) {
	bend_semitones = p_note.get_bend();
	for (int slot = 1; slot < EXPRESSION_SLOTS; slot++) {
		expression[slot - 1] = p_note.get_expression(slot);
	}
	values_of = MAX(started.load(std::memory_order_relaxed), 1u);
}

void SynthNoteContext::start_note_ramp(int p_lane, float p_value, int64_t p_position, int32_t p_frames, uint32_t p_number) {
	if (p_lane < 0 || p_lane > BEND_LANE || OutputStage::is_non_finite(p_value)) {
		return;
	}
	// What is sent before a context's first note_on() is for that note.
	const uint32_t number = MAX(p_number, 1u);
	if (number < MAX(started.load(std::memory_order_relaxed), values_of)) {
		return; // Of a note before this one
	}
	if (number > values_of) {
		clear_note_values(number);
	}
	const float limit = p_lane == BEND_LANE ? MAX_BEND : MAX_EXPRESSION;
	const float target = CLAMP(p_value, -limit, limit);
	NoteRamp &ramp = ramps[p_lane];
	float &value = lane_value(p_lane);
	const uint8_t bit = (uint8_t)(1 << p_lane);
	// A new ramp goes on from where a running one is now.
	if ((running_ramps & bit) != 0 && p_position - ramp.start < ramp.length) {
		value = (float)((double)ramp.from + ((double)ramp.to - (double)ramp.from) * (double)(p_position - ramp.start) / (double)ramp.length);
	} else if ((running_ramps & bit) != 0) {
		value = ramp.to;
	}
	if (p_frames <= 0 || OutputStage::is_non_finite(value)) {
		value = target;
		running_ramps &= (uint8_t)~bit;
		return;
	}
	ramp = { p_position, p_frames, value, target };
	running_ramps |= bit;
}

int SynthNoteContext::step_note_ramps(int64_t p_position, int p_frames) {
	if (are_values_stale()) {
		clear_note_values(started.load(std::memory_order_relaxed));
		return p_frames;
	}
	const int64_t grid = p_position - p_position % RAMP_BLOCK;
	for (int lane = 0; lane <= BEND_LANE; lane++) {
		const uint8_t bit = (uint8_t)(1 << lane);
		if ((running_ramps & bit) == 0) {
			continue;
		}
		const NoteRamp &ramp = ramps[lane];
		const int64_t into = p_position - ramp.start;
		if (into >= ramp.length) {
			lane_value(lane) = ramp.to;
			running_ramps &= (uint8_t)~bit;
			continue;
		}
		const int64_t held = MAX(grid - ramp.start, (int64_t)0); // Frames into the ramp of the value heard
		lane_value(lane) = (float)((double)ramp.from + ((double)ramp.to - (double)ramp.from) * (double)held / (double)ramp.length);
		p_frames = (int)MIN((int64_t)p_frames, MIN(grid + RAMP_BLOCK - p_position, ramp.length - into));
	}
	return p_frames;
}

void SynthNoteContext::set_note_active(bool p_on) {
	asked_release.store(0, std::memory_order_release);
	is_note_active = p_on;
}

bool SynthNoteContext::get_is_note_on() const {
	return is_note_active;
}

bool SynthNoteContext::get_is_note_triggered() const {
	return is_note_triggered;
}

void SynthNoteContext::set_note_on_time(double p_time) {
	note_on_time = p_time;
}

double SynthNoteContext::get_note_on_time() const {
	return note_on_time;
}

void SynthNoteContext::set_note_off_time(double p_time) {
	note_off_time = p_time;
}

double SynthNoteContext::get_note_off_time() const {
	return note_off_time;
}

void SynthNoteContext::note_on(float p_note, float p_velocity) {
	const uint32_t number = get_starts_asked() + 1;
	set_starts_asked(number);
	note_on_numbered(p_note, p_velocity, number);
}

void SynthNoteContext::note_on_numbered(float p_note, float p_velocity, uint32_t p_number) {
	if (p_number > started.load(std::memory_order_relaxed)) {
		started.store(p_number, std::memory_order_relaxed);
	}
	asked_release.store(0, std::memory_order_release); // Withdraws a note_off() that waits
	start_again(p_note, p_velocity);
}

void SynthNoteContext::start_again(float p_note, float p_velocity) {
	if (dropped) {
		return;
	}
	reset();
	note = p_note;
	velocity = p_velocity;
	is_note_active = true;
	is_note_triggered = true;
	note_on_time = absolute_time; // Set note_on_time to current absolute_time
	note_on_beat = NAN;
	note_off_time = 0.0; // Clear any previous note_off_time
	started_silent = !(p_velocity > 0.0f) || p_note < 0.0f;

	// Reset release state
	reset_release_state();

	// Set state to ACTIVE
	set_note_state(NOTE_STATE_ACTIVE);
}

void SynthNoteContext::note_on_key(float p_note, float p_velocity) {
	const AudioSynthPlayer *player = player_id == 0 ? nullptr : Object::cast_to<AudioSynthPlayer>(ObjectDB::get_instance(player_id));
	if (player != nullptr) {
		p_note = player->tuned_note(p_note);
	} else if (tuning_slot) {
		p_note = tuning_slot->apply(p_note);
	}
	note_on(p_note, p_velocity);
}

void SynthNoteContext::note_on_deferred(float p_note, float p_velocity) {
	AudioSynthPlayer *player = Object::cast_to<AudioSynthPlayer>(ObjectDB::get_instance(player_id));
	if (player == nullptr) {
		// Not owned by a player: nothing to queue on, apply immediately.
		note_on_key(p_note, p_velocity);
		return;
	}
	player->play_note_on_context(Ref<SynthNoteContext>(this), p_note, p_velocity);
}

void SynthNoteContext::note_off_deferred() {
	AudioSynthPlayer *player = Object::cast_to<AudioSynthPlayer>(ObjectDB::get_instance(player_id));
	if (player == nullptr) {
		note_off(absolute_time);
		return;
	}
	player->play_note_off_context(Ref<SynthNoteContext>(this));
}

void SynthNoteContext::note_off(float p_time) {
	if (!is_note_active) {
		// Already off, nothing to do
		return;
	}
	if (!releases_wait) {
		start_release(p_time);
		return;
	}
	if (is_release_asked()) {
		return; // As a second note_off() that does not wait
	}
	releases_asked = releases_asked + 1 != 0 ? releases_asked + 1 : 1;
	asked_time.store(p_time, std::memory_order_relaxed);
	asked_release.store(releases_asked, std::memory_order_release);
}

void SynthNoteContext::release_now(double p_time) {
	if (is_note_active) {
		start_release(p_time);
	}
}

void SynthNoteContext::apply_asked_release() {
	uint32_t asked = asked_release.load(std::memory_order_acquire);
	if (asked == 0) {
		return;
	}
	release_now(asked_time.load(std::memory_order_relaxed));
	// After the release, so that the note does not read as on in between. A newer
	// call keeps its own number and stays.
	asked_release.compare_exchange_strong(asked, 0, std::memory_order_acq_rel);
}

SynthNoteContext::NoteState SynthNoteContext::get_reported_state() const {
	const bool waiting = is_release_asked() && note_state < NOTE_STATE_RELEASING;
	return waiting ? NOTE_STATE_RELEASING : note_state;
}

double SynthNoteContext::get_reported_note_off_time() const {
	return is_release_asked() ? (double)asked_time.load(std::memory_order_relaxed) : note_off_time;
}

void SynthNoteContext::set_beat_clock(const SynthBeatClock &p_clock) {
	const SynthTempo &tempo = p_clock.tempo;
	if (std::isnan(note_on_beat)) {
		if (note_state != NOTE_STATE_READY) {
			note_on_beat = p_clock.beat_at(note_on_time);
		}
	} else if (tempo.bpm != beat_clock.tempo.bpm || tempo.anchor_frame != beat_clock.tempo.anchor_frame || tempo.anchor_beat != beat_clock.tempo.anchor_beat) {
		const double passed = beat_clock.beat_at(p_clock.time) - note_on_beat;
		note_on_beat = p_clock.beat_at(p_clock.time) - passed;
	}
	beat_clock = p_clock;
}

void SynthNoteContext::update_time(double p_absolute_time) {
	absolute_time = p_absolute_time;
	if (note_on_time >= 0.0) {
		note_time = absolute_time - note_on_time;
	}

	// Reset the note_triggered flag after one update cycle
	// This ensures it's only true for the first processing cycle after note_on
	if (is_note_triggered) {
		is_note_triggered = false;
	}

	// Handle state transitions based on current state
	switch (note_state) {
		case NOTE_STATE_READY:
			// Nothing to do in READY state
			break;

		case NOTE_STATE_ACTIVE:
			// Nothing to do in ACTIVE state
			break;

		case NOTE_STATE_RELEASING:
			// Check if fully released
			if (_is_fully_released) {
				set_note_state(NOTE_STATE_RELEASED);
			}
			break;

		case NOTE_STATE_RELEASED:
			// Check if all tails are done
			if (!has_active_tail) {
				set_note_state(NOTE_STATE_FINISHED);
			}
			break;

		case NOTE_STATE_FINISHED:
			// Nothing to do in FINISHED state
			break;
	}

	// Additional time-based checks for safety
	if (note_state == NOTE_STATE_RELEASING) {
		double time_since_note_off = absolute_time - note_off_time;

		// Force transition to RELEASED if it's been too long
		if (time_since_note_off > RELEASE_LIMIT_SECONDS && !rings_on) {
			_is_fully_released = true;
			set_note_state(NOTE_STATE_RELEASED);
		}
	}
}

void SynthNoteContext::end_note() {
	if (note_state >= NOTE_STATE_RELEASED) {
		return;
	}
	if (is_note_active) {
		note_off_time = absolute_time;
		is_note_active = false;
		ended_held = true;
	}
	_is_releasing = true;
	_is_fully_released = true;
	current_amplitude = 0.0f;
	set_note_state(NOTE_STATE_RELEASED);
}

void SynthNoteContext::drop() {
	is_note_active = false;
	is_note_triggered = false;
	has_active_tail = false;
	set_note_state(NOTE_STATE_FINISHED);
	dropped = true;
}

void SynthNoteContext::continue_from(const SynthNoteContext &p_old) {
	absolute_time = p_old.absolute_time;
	note_on_time = p_old.note_on_time;
	note_time = p_old.note_time;
	// Set if p_old was never rendered: the engine has yet to start the note.
	is_note_triggered = p_old.is_note_triggered;
	// A legato note counts its beats from where the one before started.
	beat_clock = p_old.beat_clock;
	note_on_beat = p_old.note_on_beat;
	current_amplitude = p_old.current_amplitude;
	release_level = 0.0f;
	_is_releasing = false;
	_is_fully_released = false;
	is_note_active = true;
	note_off_time = 0.0;
	ended_held = false;
	has_active_tail = p_old.has_active_tail;
	value_id = p_old.value_id != 0 ? p_old.value_id : p_old.voice_id;
	note_seed = p_old.note_seed;
	note_state = NOTE_STATE_ACTIVE;
	// A note gone back to may have an old level_map, of a time it no longer has.
	restarts.fetch_add(1, std::memory_order_release);
}

void SynthNoteContext::follow(const SynthNoteContext &p_note, float p_semitones) {
	absolute_time = p_note.absolute_time;
	note_on_time = p_note.note_on_time;
	note_time = p_note.note_time;
	beat_clock = p_note.beat_clock;
	note_on_beat = p_note.note_on_beat;
	level_map = p_note.level_map;
	outer_pitch_variation = p_note.pitch_variation;
	outer_tone_factor = p_note.tone_factor;
	outer_level_factor = p_note.level_factor;
	note = p_note.note + p_semitones;
	articulation = p_note.articulation;
	copy_note_values(p_note);
	if (p_note.note_state == NOTE_STATE_FINISHED) {
		end_note();
	} else if (!p_note.is_note_active && is_note_active) {
		start_release(p_note.note_off_time);
	}
}

void SynthNoteContext::follow_held(const SynthNoteContext &p_note) {
	absolute_time = p_note.absolute_time;
	note_on_time = p_note.note_on_time;
	note_time = p_note.note_time;
	beat_clock = p_note.beat_clock;
	note_on_beat = p_note.note_on_beat;
	level_map = p_note.level_map;
	note = p_note.note;
	velocity = p_note.velocity;
	articulation = p_note.articulation;
	copy_note_values(p_note);
	started_silent = p_note.started_silent;
	voice_id = p_note.voice_id;
	value_id = p_note.value_id;
	note_seed = p_note.note_seed;
	is_note_triggered = p_note.is_note_triggered;
	glide_offset = p_note.glide_offset;
	pitch_variation = p_note.pitch_variation;
	tone_factor = p_note.tone_factor;
	sounding_note = p_note.sounding_note;
	is_note_active = true;
	note_state = NOTE_STATE_ACTIVE;
}

void SynthNoteContext::finish_now() {
	if (is_note_active) {
		note_off_time = absolute_time;
		is_note_active = false;
	}
	is_note_triggered = false;
	has_active_tail = false;
	set_note_state(NOTE_STATE_FINISHED);
}

// New release state methods
void SynthNoteContext::start_release(double p_time) {
	note_off_time = p_time;
	is_note_active = false;
	_is_releasing = true;
	_is_fully_released = false;
	release_level = current_amplitude; // Capture current amplitude as release level

	// Set state to RELEASING
	set_note_state(NOTE_STATE_RELEASING);
}

float SynthNoteContext::get_amplitude() const {
	return current_amplitude;
}

void SynthNoteContext::update_amplitude(float amplitude) {
	current_amplitude = amplitude;

	// If we're releasing and amplitude has fallen below threshold, mark as fully released
	if (_is_releasing && current_amplitude < release_threshold) {
		_is_fully_released = true;
	}
}

bool SynthNoteContext::is_releasing() const {
	return _is_releasing;
}

bool SynthNoteContext::is_fully_released() const {
	return _is_fully_released;
}

void SynthNoteContext::reset_release_state() {
	_is_releasing = false;
	_is_fully_released = false;
	release_level = 0.0f;
	current_amplitude = 1.0f;
}

// State management methods
void SynthNoteContext::set_note_state(NoteState p_state) {
	if (note_state != p_state) {
		if (p_state >= NOTE_STATE_RELEASED && note_state < NOTE_STATE_RELEASED) {
			end_time = absolute_time;
		}
		note_state = p_state;
	}
}

SynthNoteContext::NoteState SynthNoteContext::get_note_state() const {
	return note_state;
}

String SynthNoteContext::get_note_state_name() const {
	switch (get_reported_state()) {
		case NOTE_STATE_READY:
			return "READY";
		case NOTE_STATE_ACTIVE:
			return "ACTIVE";
		case NOTE_STATE_RELEASING:
			return "RELEASING";
		case NOTE_STATE_RELEASED:
			return "RELEASED";
		case NOTE_STATE_FINISHED:
			return "FINISHED";
		default:
			return "UNKNOWN";
	}
}

bool SynthNoteContext::is_note_ready() const {
	return note_state == NOTE_STATE_READY;
}

bool SynthNoteContext::is_note_active_state() const {
	return get_reported_state() == NOTE_STATE_ACTIVE;
}

bool SynthNoteContext::is_note_releasing() const {
	return get_reported_state() == NOTE_STATE_RELEASING;
}

bool SynthNoteContext::is_note_released() const {
	return note_state == NOTE_STATE_RELEASED;
}

bool SynthNoteContext::is_note_finished() const {
	return note_state == NOTE_STATE_FINISHED;
}

void SynthNoteContext::set_has_active_tail(bool p_has_tail) {
	has_active_tail = p_has_tail;
}

bool SynthNoteContext::get_has_active_tail() const {
	return has_active_tail;
}

void SynthNoteContext::reset() {
	pitch_variation = 0.0f;
	tone_factor = 1.0f;
	level_factor = 1.0f;
	rings_on = false;
	absolute_time = 0.0;
	note_on_time = 0.0;
	note_time = 0.0;
	has_active_tail = false;
	is_note_triggered = false;
	ended_held = false;
	glide_offset = 0.0f;
	sounding_note = NAN;
	value_id = 0;

	// Reset to READY state
	set_note_state(NOTE_STATE_READY);

	// Reset amplitude tracking
	current_amplitude = 1.0f;
	release_level = 0.0f;

	restarts.fetch_add(1, std::memory_order_release); // After the time is back at 0
}

} // namespace godot
