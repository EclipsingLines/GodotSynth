#include "synth_audio_stream_playback.h"
#include "audio_stream_generator_engine.h"
#include "denormal_guard.h"
#include "../layers/synth_layered_engine.h"
#include "engine_factory.h"
#include "output_stage.h"
#include "output_stage_report.h"
#include "rt_check.h"
#include "synth_configuration.h"
#include <algorithm>
#include <cmath>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/utility_functions.hpp>
#include <vector>
#include <utility>

namespace godot {

namespace {
// Every playback that exists. Playbacks are created and freed off the audio thread.
std::mutex live_playbacks_mutex;
std::vector<SynthAudioStreamPlayback *> live_playbacks;
std::atomic<uint64_t> next_serial{ 1 };
// Counters of the playbacks that are gone. Guarded by live_playbacks_mutex.
SynthAudioStreamPlayback::Totals freed_totals;
} // namespace

void SynthAudioStreamPlayback::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_sample_rate", "sample_rate"), &SynthAudioStreamPlayback::set_sample_rate);
	ClassDB::bind_method(D_METHOD("get_sample_rate"), &SynthAudioStreamPlayback::get_sample_rate);
	ClassDB::bind_method(D_METHOD("get_mixed_frames"), &SynthAudioStreamPlayback::get_mixed_frames);
	ClassDB::bind_method(D_METHOD("get_late_event_count"), &SynthAudioStreamPlayback::get_late_event_count);
	ClassDB::bind_method(D_METHOD("get_stolen_note_count"), &SynthAudioStreamPlayback::get_stolen_note_count);
	ClassDB::bind_method(D_METHOD("get_shed_note_count"), &SynthAudioStreamPlayback::get_shed_note_count);
	ClassDB::bind_method(D_METHOD("get_voice_limit"), &SynthAudioStreamPlayback::get_voice_limit);
	ClassDB::bind_method(D_METHOD("get_ramp_overflow_count"), &SynthAudioStreamPlayback::get_ramp_overflow_count);
	ClassDB::bind_method(D_METHOD("get_pending_event_count"), &SynthAudioStreamPlayback::get_pending_event_count);
	ClassDB::bind_method(D_METHOD("get_clipped_sample_count"), &SynthAudioStreamPlayback::get_clipped_sample_count);
	ClassDB::bind_method(D_METHOD("get_non_finite_sample_count"), &SynthAudioStreamPlayback::get_non_finite_sample_count);
	ClassDB::bind_method(D_METHOD("is_master_chain_bypassed"), &SynthAudioStreamPlayback::is_master_chain_bypassed);
	ClassDB::bind_method(D_METHOD("set_output_stage", "soft_clip", "headroom_db"), &SynthAudioStreamPlayback::set_output_stage);
	ClassDB::bind_method(D_METHOD("get_active_voice_count"), &SynthAudioStreamPlayback::get_active_voice_count);
	ClassDB::bind_method(D_METHOD("get_dsp_load"), &SynthAudioStreamPlayback::get_dsp_load);
	ClassDB::bind_method(D_METHOD("get_dsp_load_peak"), &SynthAudioStreamPlayback::get_dsp_load_peak);
	ClassDB::bind_method(D_METHOD("set_meter_enabled", "enabled"), &SynthAudioStreamPlayback::set_meter_enabled);
	ClassDB::bind_method(D_METHOD("is_meter_enabled"), &SynthAudioStreamPlayback::is_meter_enabled);
	ClassDB::bind_method(D_METHOD("set_meter_release_ms", "ms"), &SynthAudioStreamPlayback::set_meter_release_ms);
	ClassDB::bind_method(D_METHOD("get_level"), &SynthAudioStreamPlayback::get_level);
	ClassDB::bind_method(D_METHOD("get_peak"), &SynthAudioStreamPlayback::get_peak);
	ClassDB::bind_method(D_METHOD("get_band_level", "band"), &SynthAudioStreamPlayback::get_band_level);
	ClassDB::bind_method(D_METHOD("render_offline", "frames"), &SynthAudioStreamPlayback::render_offline);
	ClassDB::bind_method(D_METHOD("queue_note", "config", "note", "velocity"), &SynthAudioStreamPlayback::queue_note);
	ClassDB::bind_method(D_METHOD("queue_note_at", "config", "note", "velocity", "on_frame", "off_frame"), &SynthAudioStreamPlayback::queue_note_at, DEFVAL(-1));
	ClassDB::bind_method(D_METHOD("queue_note_off", "context"), &SynthAudioStreamPlayback::queue_note_off);
	ClassDB::bind_method(D_METHOD("release_all", "frame"), &SynthAudioStreamPlayback::release_all_voices, DEFVAL(-1));
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "sample_rate"), "set_sample_rate", "get_sample_rate");
}

SynthAudioStreamPlayback::SynthAudioStreamPlayback() :
		load_slot(SynthLoadLimit::claim_slot()), serial(next_serial.fetch_add(1)) {
	std::lock_guard<std::mutex> lock(live_playbacks_mutex);
	live_playbacks.push_back(this);
}

SynthAudioStreamPlayback::~SynthAudioStreamPlayback() {
	SynthLoadLimit::release_slot(load_slot);
	std::lock_guard<std::mutex> lock(live_playbacks_mutex);
	if (load_meter.has_rendered()) {
		freed_totals.add_counters(*this);
	}
	live_playbacks.erase(std::remove(live_playbacks.begin(), live_playbacks.end(), this), live_playbacks.end());
}

void SynthAudioStreamPlayback::keep_remaining_alive() {
	std::lock_guard<std::mutex> lock(live_playbacks_mutex);
	for (SynthAudioStreamPlayback *playback : live_playbacks) {
		// What no voice or event holds any more need not leak with it.
		playback->collect();
		// Two references: Godot calls into the extension again when the count drops to one.
		playback->reference();
		playback->reference();
	}
	live_playbacks.clear();
}

bool SynthAudioStreamPlayback::has_remaining() {
	std::lock_guard<std::mutex> lock(live_playbacks_mutex);
	return !live_playbacks.empty();
}

void SynthAudioStreamPlayback::Totals::add_counters(const SynthAudioStreamPlayback &p_playback) {
	stolen_notes += p_playback.get_stolen_note_count();
	shed_notes += p_playback.get_shed_note_count();
	late_events += p_playback.get_late_event_count();
	clipped_samples += p_playback.get_clipped_sample_count();
	non_finite_samples += p_playback.get_non_finite_sample_count();
	ramp_overflows += p_playback.get_ramp_overflow_count();
}

SynthAudioStreamPlayback::Totals SynthAudioStreamPlayback::get_totals() {
	std::lock_guard<std::mutex> lock(live_playbacks_mutex);
	Totals totals = freed_totals;
	const int64_t now = SynthLoadMeter::now_nsec();
	for (const SynthAudioStreamPlayback *playback : live_playbacks) {
		// Only what has been mixed live: never an offline playback, also not
		// before its first render_offline(). The mark stays, so nothing falls.
		if (!playback->load_meter.has_rendered()) {
			continue;
		}
		totals.add_counters(*playback);
		if (playback->load_meter.is_live(now) && !playback->retired.load(std::memory_order_relaxed)) {
			totals.playbacks++;
			totals.dsp_load += playback->load_meter.get_load(now);
			totals.dsp_load_peak += playback->load_meter.get_peak(now);
			totals.voices += playback->voices_published.load(std::memory_order_relaxed);
			totals.pending_events += playback->get_pending_event_count();
			totals.limited_playbacks += playback->get_voice_limit() > 0 ? 1 : 0;
		}
	}
	return totals;
}

void SynthAudioStreamPlayback::set_generator(const Ref<AudioStreamGenerator> &p_generator) {
	generator = p_generator;
}

void SynthAudioStreamPlayback::set_sample_rate(float p_sample_rate) {
	sample_rate = p_sample_rate;
}

// Clock management methods
double SynthAudioStreamPlayback::get_current_time() const {
	return current_time.load(std::memory_order_relaxed);
}

int64_t SynthAudioStreamPlayback::get_mixed_frames() const {
	return mixed_frames.load(std::memory_order_acquire);
}

int64_t SynthAudioStreamPlayback::get_late_event_count() const {
	return late_events.load(std::memory_order_relaxed);
}

int64_t SynthAudioStreamPlayback::get_ramp_overflow_count() const {
	return ramp_overflows.load(std::memory_order_relaxed);
}

int64_t SynthAudioStreamPlayback::get_stolen_note_count() const {
	return stolen_notes.load(std::memory_order_relaxed);
}

int SynthAudioStreamPlayback::get_pending_event_count() const {
	return pending_count_published.load(std::memory_order_relaxed);
}

float SynthAudioStreamPlayback::get_sample_rate() const {
	return sample_rate;
}

int64_t SynthAudioStreamPlayback::get_clipped_sample_count() const {
	return clipped_samples.load(std::memory_order_relaxed);
}

int64_t SynthAudioStreamPlayback::get_non_finite_sample_count() const {
	return non_finite_samples.load(std::memory_order_relaxed);
}

bool SynthAudioStreamPlayback::is_master_chain_bypassed() const {
	return master_bypassed.load(std::memory_order_relaxed);
}

void SynthAudioStreamPlayback::set_output_stage(bool p_soft_clip, float p_headroom_db) {
	ERR_FAIL_COND_MSG(!Math::is_finite(p_headroom_db), "SynthAudioStreamPlayback: headroom_db must be finite.");
	const float db = CLAMP(p_headroom_db, 0.0f, OutputStage::MAX_HEADROOM_DB);
	headroom_gain.store(OutputStage::headroom_to_gain(db), std::memory_order_relaxed);
	soft_clip.store(p_soft_clip, std::memory_order_relaxed);
}

// Main thread only. Never call this on a playback the AudioServer is mixing:
// it runs the audio thread's _mix on the calling thread.
PackedVector2Array SynthAudioStreamPlayback::render_offline(int p_frames) {
	PackedVector2Array output;
	ERR_FAIL_COND_V_MSG(p_frames < 0 || p_frames > (1 << 26), output, "SynthAudioStreamPlayback: invalid frame count.");
	if (p_frames == 0) {
		return output;
	}

	offline.store(true, std::memory_order_relaxed);

	// Main thread, so the allocation is fine (the audio thread's buffers are fixed).
	std::vector<AudioFrame> buffer(p_frames);
	_mix(buffer.data(), 1.0f, p_frames);

	output.resize(p_frames);
	Vector2 *dst = output.ptrw();
	for (int i = 0; i < p_frames; i++) {
		dst[i] = Vector2(buffer[i].left, buffer[i].right);
	}
	return output;
}

void SynthAudioStreamPlayback::set_macro_block(const std::shared_ptr<SynthMacroBlock> &p_block) {
	if (macro_owner == p_block || !p_block) {
		return;
	}
	ERR_FAIL_COND_MSG(macro_owner != nullptr, "SynthAudioStreamPlayback: the macro values cannot be replaced.");
	macro_owner = p_block;
	macros.store(p_block.get(), std::memory_order_release);
}

void SynthAudioStreamPlayback::set_level_tap(const std::shared_ptr<SynthLevelTap> &p_tap) {
	if (level_owner == p_tap || !p_tap) {
		return;
	}
	ERR_FAIL_COND_MSG(level_owner != nullptr, "SynthAudioStreamPlayback: the level tap cannot be replaced.");
	level_owner = p_tap;
	levels.store(p_tap.get(), std::memory_order_release);
}

bool SynthAudioStreamPlayback::is_level_tap_full() const {
	return level_owner && level_owner->has_refused();
}

float SynthAudioStreamPlayback::get_band_level(int p_band) const {
	ERR_FAIL_INDEX_V_MSG(p_band, 3, 0.0f, "SynthAudioStreamPlayback: unknown band.");
	return meter.get((SynthMeter::Value)(SynthMeter::LOW + p_band));
}

// Glides are dated on this playback's clock, so they end here. The voices and the
// master chain go on reading the values that the next playback advances.
void SynthAudioStreamPlayback::release_macros() {
	if (macros.load(std::memory_order_relaxed) != nullptr) {
		macro_owner->finish_all();
		macros.store(nullptr, std::memory_order_release);
	}
}

float SynthAudioStreamPlayback::tuned_note(const Ref<SynthConfiguration> &p_config, float p_note) const {
	return tuning_slot && p_config->uses_tuning() ? tuning_slot->apply(p_note) : p_note;
}

// Main thread. Builds the same voice/context pair SynthOfflineRenderer does, but
// feeds it through the event queue so _mix itself plays it.
Ref<SynthNoteContext> SynthAudioStreamPlayback::queue_note(const Ref<SynthConfiguration> &p_config, float p_note, float p_velocity) {
	ERR_FAIL_COND_V_MSG(p_config.is_null(), Ref<SynthNoteContext>(), "SynthAudioStreamPlayback: config is null.");

	if (OutputStage::reject_non_finite(p_note, "note") || OutputStage::reject_non_finite(p_velocity, "velocity")) {
		return Ref<SynthNoteContext>();
	}

	Ref<AudioStreamGeneratorEngine> engine = EngineFactory::create_engine_from_config(p_config);
	ERR_FAIL_COND_V_MSG(engine.is_null(), Ref<SynthNoteContext>(), "SynthAudioStreamPlayback: the configuration produced no engine.");
	engine->set_sample_rate(sample_rate);
	// No player sets a macro here: the voice plays the defaults.
	synth_bind_macros(engine, synth_default_macros(p_config));
	if (!level_owner) {
		set_level_tap(std::make_shared<SynthLevelTap>());
	}
	synth_bind_levels(engine, level_owner);

	Ref<SynthVoice> voice;
	voice.instantiate();
	voice->set_engine(engine);

	Ref<SynthNoteContext> context;
	context.instantiate();
	context->set_voice_id(next_voice_id++);
	p_note = tuned_note(p_config, p_note);
	if (p_config->uses_tuning()) {
		context->set_tuning_slot(tuning_slot);
	}

	SynthNoteEvent events[2];
	events[0].type = SynthNoteEvent::START_VOICE;
	events[0].voice = voice;
	events[0].context = context;
	events[1].type = SynthNoteEvent::NOTE_ON;
	events[1].context = context;
	events[1].note = p_note;
	events[1].velocity = p_velocity;
	events[1].note_start = 1;
	context->set_starts_asked(1);
	if (!push_events(events, 2)) {
		return Ref<SynthNoteContext>();
	}

	return context;
}

Ref<SynthNoteContext> SynthAudioStreamPlayback::queue_note_at(const Ref<SynthConfiguration> &p_config, float p_note, float p_velocity, int64_t p_on_frame, int64_t p_off_frame) {
	ERR_FAIL_COND_V_MSG(p_config.is_null(), Ref<SynthNoteContext>(), "SynthAudioStreamPlayback: config is null.");
	ERR_FAIL_COND_V_MSG(p_on_frame < 0, Ref<SynthNoteContext>(), "SynthAudioStreamPlayback: on_frame must be >= 0.");
	ERR_FAIL_COND_V_MSG(p_off_frame >= 0 && p_off_frame < p_on_frame, Ref<SynthNoteContext>(), "SynthAudioStreamPlayback: off_frame is before on_frame.");

	if (OutputStage::reject_non_finite(p_note, "note") || OutputStage::reject_non_finite(p_velocity, "velocity")) {
		return Ref<SynthNoteContext>();
	}

	Ref<AudioStreamGeneratorEngine> engine = EngineFactory::create_engine_from_config(p_config);
	ERR_FAIL_COND_V_MSG(engine.is_null(), Ref<SynthNoteContext>(), "SynthAudioStreamPlayback: the configuration produced no engine.");
	engine->set_sample_rate(sample_rate);
	// No player sets a macro here: the voice plays the defaults.
	synth_bind_macros(engine, synth_default_macros(p_config));
	if (!level_owner) {
		set_level_tap(std::make_shared<SynthLevelTap>());
	}
	synth_bind_levels(engine, level_owner);

	Ref<SynthVoice> voice;
	voice.instantiate();
	voice->set_engine(engine);

	Ref<SynthNoteContext> context;
	context.instantiate();
	context->set_voice_id(next_voice_id++);
	p_note = tuned_note(p_config, p_note);
	if (p_config->uses_tuning()) {
		context->set_tuning_slot(tuning_slot);
	}

	SynthNoteEvent events[3];
	events[0].type = SynthNoteEvent::START_VOICE;
	events[0].voice = voice;
	events[0].context = context;
	events[0].frame = p_on_frame;
	events[1].type = SynthNoteEvent::NOTE_ON;
	events[1].context = context;
	events[1].note = p_note;
	events[1].velocity = p_velocity;
	events[1].note_start = 1;
	context->set_starts_asked(1);
	events[1].frame = p_on_frame;
	events[2].type = SynthNoteEvent::NOTE_OFF;
	events[2].context = context;
	events[2].frame = p_off_frame;
	if (!push_events(events, p_off_frame >= 0 ? 3 : 2)) {
		return Ref<SynthNoteContext>();
	}

	return context;
}

bool SynthAudioStreamPlayback::queue_note_off(const Ref<SynthNoteContext> &p_context) {
	ERR_FAIL_COND_V_MSG(p_context.is_null(), false, "SynthAudioStreamPlayback: context is null.");

	SynthNoteEvent event;
	event.type = SynthNoteEvent::NOTE_OFF;
	event.context = p_context;
	return push_event(event);
}

bool SynthAudioStreamPlayback::queue_gain_ramp(float p_gain, int64_t p_frame, int p_ramp_frames, int p_stage) {
	ERR_FAIL_INDEX_V_MSG(p_stage, GAIN_STAGES, false, "SynthAudioStreamPlayback: invalid gain stage.");
	if (OutputStage::reject_non_finite(p_gain, "gain")) {
		return false;
	}
	SynthNoteEvent event;
	event.type = SynthNoteEvent::GAIN_RAMP;
	event.frame = p_frame;
	event.value = p_gain;
	event.ramp_frames = MAX(0, p_ramp_frames);
	event.gain_stage = (uint8_t)p_stage;
	return push_event(event);
}

bool SynthAudioStreamPlayback::queue_pitch_scale_ramp(float p_scale, int64_t p_frame, int p_ramp_frames) {
	if (OutputStage::reject_non_finite(p_scale, "scale")) {
		return false;
	}
	SynthNoteEvent event;
	event.type = SynthNoteEvent::PITCH_RAMP;
	event.frame = p_frame;
	event.value = p_scale;
	event.ramp_frames = MAX(0, p_ramp_frames);
	return push_event(event);
}

SynthNoteEvent SynthAudioStreamPlayback::tempo_event(double p_bpm, int64_t p_frame, double p_beat) {
	SynthNoteEvent event;
	event.type = SynthNoteEvent::SET_TEMPO;
	event.frame = p_frame < 0 ? -1 : p_frame;
	event.anchor_frame = p_frame;
	event.bpm = p_bpm;
	event.beat = p_beat;
	return event;
}

bool SynthAudioStreamPlayback::queue_tempo(double p_bpm, int64_t p_frame, double p_beat) {
	SynthNoteEvent event = tempo_event(p_bpm, p_frame, p_beat);
	// A position given for a frame that has passed is not a late event.
	if (event.frame >= 0 && event.frame < get_mixed_frames()) {
		event.frame = -1;
	}
	return push_event(event);
}

// ---------------------------------------------------------------------------
// Event queue
// ---------------------------------------------------------------------------

bool SynthAudioStreamPlayback::push_event(const SynthNoteEvent &p_event) {
	return push_events(&p_event, 1);
}

bool SynthAudioStreamPlayback::push_events(const SynthNoteEvent *p_events, int p_count, bool p_count_refused) {
	std::unique_lock<std::mutex> lock = lock_producers();

	bool release = true;
	int waiting = 0; // Events that will count against the pending array.
	for (int i = 0; i < p_count; i++) {
		release = release && (p_events[i].type == SynthNoteEvent::NOTE_OFF || p_events[i].type == SynthNoteEvent::RELEASE_ALL || p_events[i].type == SynthNoteEvent::SILENCE);
		waiting += takes_pending_slot(p_events[i]) ? 1 : 0;
	}
	const int reserve = release ? 0 : RELEASE_RESERVE;
	if (p_count > get_free_ring_slots() - reserve || (waiting > 0 && waiting > get_free_pending_slots() - reserve)) {
		if (p_count_refused) {
			count_refused(p_count);
		}
		return false; // Full: the audio thread is not draining, or too much is scheduled ahead.
	}

	push_events_locked(p_events, p_count);
	return true;
}

std::unique_lock<std::mutex> SynthAudioStreamPlayback::lock_producers() {
	// Producers are serialised so the queue is safe to use from any
	// non-audio thread. The audio thread never takes this lock.
	return std::unique_lock<std::mutex>(producer_mutex);
}

// The audio thread only ever makes more room, so under lock_producers() the answers stay true.
int SynthAudioStreamPlayback::get_free_ring_slots() const {
	const uint32_t queued = event_write_index.load(std::memory_order_relaxed) - event_read_index.load(std::memory_order_acquire);
	return EVENT_QUEUE_SIZE - (int)queued;
}

int SynthAudioStreamPlayback::get_free_pending_slots() const {
	return PENDING_EVENT_CAPACITY - outstanding_events.load(std::memory_order_acquire);
}

int SynthAudioStreamPlayback::get_free_event_slots(bool p_release) const {
	int room = MIN(get_free_ring_slots(), get_free_pending_slots());
	if (!p_release) {
		room -= RELEASE_RESERVE;
	}
	return MAX(room, 0);
}

// The caller holds lock_producers() and has checked that p_count events fit.
void SynthAudioStreamPlayback::push_events_locked(const SynthNoteEvent *p_events, int p_count) {
	const uint32_t write = event_write_index.load(std::memory_order_relaxed);
	int waiting = 0;
	bool changes_chain = false;
	for (int i = 0; i < p_count; i++) {
		changes_chain = changes_chain || p_events[i].type == SynthNoteEvent::SET_MASTER_CHAIN;
		keep_locked(p_events[i]);
		event_queue[(write + i) & (EVENT_QUEUE_SIZE - 1)] = p_events[i];
		event_queue[(write + i) & (EVENT_QUEUE_SIZE - 1)].serial = ++push_serial;
		waiting += takes_pending_slot(p_events[i]) ? 1 : 0;
	}
	outstanding_events.fetch_add(waiting, std::memory_order_relaxed);
	event_write_index.store(write + p_count, std::memory_order_release);
	// A change of chain every time: a chain that is done with is large.
	if (changes_chain || kept_contexts.size() + kept_voices.size() + kept_sets.size() >= collect_at) {
		collect_locked();
	}
}

void SynthAudioStreamPlayback::keep_locked(const SynthNoteEvent &p_event) {
	if (p_event.chain.is_valid()) {
		kept_chains.push_back(p_event.chain);
	}
	if (p_event.context.is_valid() && p_event.context->kept_by != serial) {
		p_event.context->kept_by = serial;
		kept_contexts.push_back(p_event.context);
	}
	if (p_event.voice.is_valid() && p_event.voice->kept_by != serial) {
		p_event.voice->kept_by = serial;
		kept_voices.push_back(p_event.voice);
	}
	if (p_event.targets && std::find(kept_sets.rbegin(), kept_sets.rend(), p_event.targets) == kept_sets.rend()) {
		kept_sets.push_back(p_event.targets);
	}
	// Newest last, and nearly always the one asked for.
	if (p_event.pool.is_valid() && std::find(kept_pools.rbegin(), kept_pools.rend(), p_event.pool) == kept_pools.rend()) {
		collect_locked(); // A new pool: the one before it may be done with.
		kept_pools.push_back(p_event.pool);
	}
}

void SynthAudioStreamPlayback::collect() {
	std::unique_lock<std::mutex> lock = lock_producers();
	collect_locked();
}

// An object with one reference is held by this list alone: the audio thread cannot
// get hold of it again.
void SynthAudioStreamPlayback::collect_locked() {
	// The slots the audio thread has read still hold the chains it gave back.
	const uint32_t write = event_write_index.load(std::memory_order_relaxed);
	const uint32_t read = event_read_index.load(std::memory_order_acquire);
	for (uint32_t i = write; i != read + EVENT_QUEUE_SIZE; i++) {
		event_queue[i & (EVENT_QUEUE_SIZE - 1)].chain.unref();
	}
	kept_chains.erase(std::remove_if(kept_chains.begin(), kept_chains.end(), [](const Ref<EffectChain> &chain) {
		return chain->get_reference_count() == 1;
	}),
			kept_chains.end());
	// A pool takes its voices with it, so it stays while the mix holds one.
	kept_pools.erase(std::remove_if(kept_pools.begin(), kept_pools.end(), [](const Ref<SynthVoicePool> &pool) {
		if (pool->get_reference_count() > 1) {
			return false;
		}
		for (int i = 0; i < pool->get_voice_count(); i++) {
			if (pool->get_voice(i)->get_reference_count() > 1) {
				return false;
			}
		}
		return true;
	}),
			kept_pools.end());
	kept_voices.erase(std::remove_if(kept_voices.begin(), kept_voices.end(), [](const Ref<SynthVoice> &voice) {
		return voice->get_reference_count() == 1;
	}),
			kept_voices.end());
	// After the pools, which cache their sets.
	kept_sets.erase(std::remove_if(kept_sets.begin(), kept_sets.end(), [](const std::shared_ptr<SynthParameterSet> &set) {
		return set.use_count() == 1;
	}),
			kept_sets.end());
	// After the voices, which hold the context of their last note.
	kept_contexts.erase(std::remove_if(kept_contexts.begin(), kept_contexts.end(), [](const Ref<SynthNoteContext> &context) {
		return context->get_reference_count() == 1;
	}),
			kept_contexts.end());
	// Twice what is left, so that the work per event stays constant.
	collect_at = MAX((size_t)64, 2 * (kept_contexts.size() + kept_voices.size() + kept_sets.size()));
}

void SynthAudioStreamPlayback::count_refused(int p_count) {
	late_events.fetch_add(p_count, std::memory_order_relaxed);
}

// Audio thread. What the bus gives back stays in the event: even a reference
// count costs a lock, so the producers let go of it (see collect_locked()).
void SynthAudioStreamPlayback::apply_master_chain(SynthNoteEvent &p_event) {
	master_bus.change_chain(p_event.chain, p_event.value, sample_rate, p_event.ramp_frames);
	master_chain_number = p_event.chain_number;
	// The tail was measured before the chain's macros were connected.
	master_changed = master_changed || macros.load(std::memory_order_acquire) != nullptr;
	parameter_ramps.drop_master();
}

// Audio thread. Applies one event's effect.
void SynthAudioStreamPlayback::apply_event(SynthNoteEvent &p_event) {
	switch (p_event.type) {
		case SynthNoteEvent::START_VOICE:
			start_voice(p_event.voice, p_event.context);
			break;
		case SynthNoteEvent::START_NOTE:
			start_note(p_event);
			break;
		case SynthNoteEvent::SET_NOTE_PARAMETER:
			if (p_event.pool.is_valid() && !OutputStage::is_non_finite(p_event.value)) {
				SynthVoicePool::MonoState &mono = p_event.pool->mono;
				if (mono.waiting_count > 0 && mono.is_waiting(p_event.context.ptr())) {
					// No voice plays it yet: applied when one does (mono_note()).
					if (mono.control_count < SynthVoicePool::MonoState::WAITING_CONTROLS) {
						mono.controls[mono.control_count++] = { p_event.context.ptr(), p_event.slot, p_event.value };
					}
				} else {
					apply_note_control(p_event.pool, p_event.slot, p_event.context.ptr(), p_event.value);
				}
			}
			break;
		case SynthNoteEvent::NOTE_ON:
			if (p_event.context.is_valid()) {
				p_event.context->note_on_numbered(p_event.note, p_event.velocity, p_event.note_start);
			}
			break;
		case SynthNoteEvent::NOTE_OFF:
			if (p_event.context.is_valid()) {
				p_event.context->release_now(p_event.context->get_absolute_time());
			}
			break;
		case SynthNoteEvent::RELEASE_ALL:
			release_held(); // Or a held note would take over from the released one.
			for (int i = 0; i < active_voice_count; i++) {
				if (active_voices[i].is_valid()) {
					// Not get_context(): that resets the context for a new note.
					SynthNoteContext *voice_context = active_voices[i]->get_context_ptr();
					if (voice_context != nullptr) {
						voice_context->release_now(voice_context->get_absolute_time());
					}
				}
			}
			break;
		case SynthNoteEvent::SET_PARAMETER:
		case SynthNoteEvent::RAMP_PARAMETER: {
			// The entry points report and reject non-finite values; this covers
			// events pushed directly. A change for a master chain that has been
			// replaced is dropped with it.
			const SynthParameterSet *set = p_event.targets.get();
			if (set == nullptr || OutputStage::is_non_finite(p_event.value) || (set->pool == 0 && set->chain != master_chain_number)) {
				break;
			}
			// The tail is measured once, after all the events of this frame, and
			// once before them for what running ramps had reached.
			if (set->pool == 0 && !master_changed) {
				if (!parameter_ramps.is_empty()) {
					master_bus.parameters_moved(sample_rate);
				}
				master_changed = true;
			}
			const int32_t length = p_event.type == SynthNoteEvent::RAMP_PARAMETER ? p_event.ramp_frames : 0;
			if (!parameter_ramps.start(p_event.targets, p_event.value, p_event.frame, length)) {
				ramp_overflows.fetch_add(1, std::memory_order_relaxed);
			}
		} break;
		case SynthNoteEvent::SET_MACRO:
			// Not after release_macros(): the values follow the next playback's clock.
			if (macros.load(std::memory_order_acquire) != nullptr && !OutputStage::is_non_finite(p_event.value)) {
				macro_owner->set_target(p_event.macro, CLAMP(p_event.value, 0.0f, 1.0f), p_event.frame, p_event.ramp_frames, sample_rate);
				macro_owner->keep_value(p_event.macro);
			}
			break;
		case SynthNoteEvent::SET_TEMPO:
			// p_event.frame is the frame it is applied on.
			if (std::isnan(p_event.beat)) {
				tempo.anchor_beat += (double)(p_event.frame - tempo.anchor_frame) * tempo.bpm / (60.0 * sample_rate);
				tempo.anchor_frame = p_event.frame;
			} else {
				tempo.anchor_beat = p_event.beat;
				tempo.anchor_frame = p_event.anchor_frame;
			}
			tempo.bpm = p_event.bpm;
			break;
		case SynthNoteEvent::SET_MASTER_CHAIN:
			apply_master_chain(p_event); // A scheduled one
			break;
		case SynthNoteEvent::SILENCE:
			silence(p_event.serial);
			break;
		case SynthNoteEvent::DROPPED:
			break;
		case SynthNoteEvent::NOTE_EXPRESSION:
			if (p_event.context.is_valid()) {
				p_event.context->start_note_ramp(p_event.lane, p_event.value, p_event.frame, p_event.ramp_frames, p_event.note_start);
			}
			break;
		case SynthNoteEvent::PITCH_RAMP: {
			if (OutputStage::is_non_finite(p_event.value)) {
				break;
			}
			// A new ramp goes on from the scale there is.
			pitch_ramp.start = pitch_ramp.current;
			pitch_ramp.target = CLAMP(p_event.value, PITCH_SCALE_MIN, PITCH_SCALE_MAX);
			if (p_event.ramp_frames <= 0) {
				pitch_ramp.current = pitch_ramp.target;
				pitch_ramp.ramp_total = 0;
			} else {
				pitch_ramp.ramp_total = p_event.ramp_frames;
				pitch_ramp.ramp_pos = 0;
			}
		} break;
		case SynthNoteEvent::GAIN_RAMP: {
			if (OutputStage::is_non_finite(p_event.value)) {
				break; // CLAMP lets NaN through, and the gain would stay NaN.
			}
			const float target = CLAMP(p_event.value, 0.0f, 4.0f);
			if (p_event.gain_stage >= GAIN_STAGES) {
				break;
			}
			// A new ramp goes on from the gain its stage has; the others run on.
			GainStage &stage = gain_stages[p_event.gain_stage];
			stage.start = stage.current;
			stage.target = target;
			if (p_event.ramp_frames <= 0) {
				stage.current = target;
				stage.ramp_total = 0;
			} else {
				stage.ramp_total = p_event.ramp_frames;
				stage.ramp_pos = 0;
			}
		} break;
	}
}

// Audio thread. Allocates and frees nothing: the queued references are also held by the
// producer side (keep_locked). The work is bounded by the voices, the pending events and
// the size of the effects' buffers.
void SynthAudioStreamPlayback::silence(uint32_t p_serial) {
	// Notes asked for before and still to come.
	for (int i = 0; i < pending_count; i++) {
		SynthNoteEvent &event = pending_events[i];
		if ((int32_t)(event.serial - p_serial) >= 0) {
			continue;
		}
		switch (event.type) {
			case SynthNoteEvent::START_VOICE:
			case SynthNoteEvent::START_NOTE:
				if (event.context.is_valid()) {
					event.context->drop();
				}
				event.type = SynthNoteEvent::DROPPED;
				break;
			case SynthNoteEvent::NOTE_ON:
			case SynthNoteEvent::NOTE_OFF:
			case SynthNoteEvent::SET_NOTE_PARAMETER:
			case SynthNoteEvent::NOTE_EXPRESSION:
				event.type = SynthNoteEvent::DROPPED;
				break;
			default:
				break;
		}
	}
	drop_tracked(); // Held and waiting mono notes
	while (active_voice_count > 0) {
		SynthVoice *voice = active_voices[active_voice_count - 1].ptr();
		AudioStreamGeneratorEngine *engine = voice->get_engine_ptr();
		if (engine != nullptr) {
			engine->reset_realtime(); // Its effects too
			engine->forget_output(); // And what fades of a stolen note
		}
		voice->reset(); // The note reads as finished
		remove_active_voice_at(active_voice_count - 1);
	}
	master_bus.silence();
	sounded_until = 0;
	shed_pos = shed_length = 0;
}

void SynthAudioStreamPlayback::clear_event(SynthNoteEvent &p_event) {
	p_event.voice.unref();
	p_event.context.unref();
	p_event.targets.reset();
	p_event.pool.unref();
	// Not the chain: see apply_master_chain().
}

void SynthAudioStreamPlayback::abandon() {
	std::unique_lock<std::mutex> lock = lock_producers();
	// Every note that has not left the mix is in an active voice or has a
	// START_NOTE or START_VOICE event waiting.
	const auto drop = [](SynthNoteEvent &p_event) {
		if ((p_event.type == SynthNoteEvent::START_VOICE || p_event.type == SynthNoteEvent::START_NOTE) && p_event.context.is_valid()) {
			p_event.context->drop();
		}
		clear_event(p_event);
		p_event.chain.unref();
	};

	uint32_t read = event_read_index.load(std::memory_order_relaxed);
	const uint32_t write = event_write_index.load(std::memory_order_acquire);
	while (read != write) {
		drop(event_queue[read & (EVENT_QUEUE_SIZE - 1)]);
		read++;
	}
	event_read_index.store(read, std::memory_order_release);

	for (int i = 0; i < pending_count; i++) {
		drop(pending_events[i]);
	}
	pending_count = 0;
	drop_tracked();
	pending_count_published.store(0, std::memory_order_release);
	outstanding_events.store(0, std::memory_order_release);
	// Changes under way arrive: the voices and their values are used again.
	parameter_ramps.finish_all();
	release_macros();
	levels.store(nullptr, std::memory_order_release);

	while (active_voice_count > 0) {
		const Ref<SynthNoteContext> context = active_voices[active_voice_count - 1]->get_current_context();
		if (context.is_valid()) {
			context->drop();
		}
		remove_active_voice_at(active_voice_count - 1);
	}
	abandoned = true;
}

// Audio thread. Drains the ring buffer into the pending array, sorted by frame.
// No allocation and no locking: Ref copies only touch reference counts.
//
// Late rule: frame == -1 or frame == block_start is on time, not late.
// 0 <= frame < block_start is applied at the block start and counted. Producers
// keep outstanding_events within the pending array, so none is dropped here.
void SynthAudioStreamPlayback::process_events(int64_t p_block_start) {
	uint32_t read = event_read_index.load(std::memory_order_relaxed);
	const uint32_t write = event_write_index.load(std::memory_order_acquire);

	while (read != write) {
		SynthNoteEvent &event = event_queue[read & (EVENT_QUEUE_SIZE - 1)];

		if (event.type == SynthNoteEvent::SET_MASTER_CHAIN && event.frame < 0) {
			// It replaces the changes still scheduled, too.
			for (int i = 0; i < pending_count; i++) {
				if (pending_events[i].type == SynthNoteEvent::SET_MASTER_CHAIN) {
					pending_events[i].type = SynthNoteEvent::DROPPED;
				}
			}
			apply_master_chain(event);
			event.voice.unref();
			event.context.unref();
			event.targets.reset();
			event.pool.unref();
			read++;
			event_read_index.store(read, std::memory_order_release);
			continue;
		}

		int64_t frame = event.frame;
		const bool late = frame >= 0 && frame < p_block_start;
		if (late) {
			late_events.fetch_add(1, std::memory_order_relaxed);
		}
		if (frame < p_block_start) {
			frame = p_block_start;
		}
		// A late ramp still ends on its frame: the ramp after it starts from there.
		// A gain keeps a few milliseconds of it, or the rest of the way would click.
		if (late && (event.type == SynthNoteEvent::RAMP_PARAMETER || event.type == SynthNoteEvent::GAIN_RAMP || event.type == SynthNoteEvent::PITCH_RAMP || event.type == SynthNoteEvent::SET_MACRO || event.type == SynthNoteEvent::NOTE_EXPRESSION)) {
			const bool audible = event.type == SynthNoteEvent::GAIN_RAMP || event.type == SynthNoteEvent::PITCH_RAMP || event.type == SynthNoteEvent::NOTE_EXPRESSION;
			const int32_t shortest = audible ? MIN(event.ramp_frames, LATE_GAIN_RAMP_FRAMES) : 0;
			event.ramp_frames = (int32_t)MAX((int64_t)shortest, event.ramp_frames - (p_block_start - event.frame));
		}

		if (pending_count >= PENDING_EVENT_CAPACITY) { // Not reachable: see outstanding_events.
			if (!late) { // One count per event.
				late_events.fetch_add(1, std::memory_order_relaxed);
			}
			clear_event(event);
			outstanding_events.fetch_sub(1, std::memory_order_release);
			read++;
			event_read_index.store(read, std::memory_order_release);
			continue;
		}

		// Stable insertion: equal frames keep their push order.
		int i = pending_count;
		while (i > 0 && pending_events[i - 1].frame > frame) {
			i--;
		}
		// The empty slot at the end takes the event and moves down to its place.
		// std::swap moves the references: none is counted, so none takes a lock.
		event.frame = frame;
		std::swap(pending_events[pending_count], event);
		for (int j = pending_count; j > i; j--) {
			std::swap(pending_events[j], pending_events[j - 1]);
		}
		pending_count++;

		read++;
		event_read_index.store(read, std::memory_order_release);
	}

	pending_count_published.store(pending_count, std::memory_order_release);
}

void SynthAudioStreamPlayback::apply_pending_until(int64_t p_frame) {
	int n = 0;
	while (n < pending_count && pending_events[n].frame <= p_frame) {
		n++;
	}
	if (n == 0) {
		return;
	}

	for (int i = 0; i < n; i++) {
		apply_event(pending_events[i]);
	}

	for (int i = 0; i < n; i++) {
		clear_event(pending_events[i]);
	}
	for (int i = 0; i < pending_count - n; i++) {
		std::swap(pending_events[i], pending_events[i + n]);
	}
	pending_count -= n;
	pending_count_published.store(pending_count, std::memory_order_release);
	outstanding_events.fetch_sub(n, std::memory_order_release);
}

void SynthAudioStreamPlayback::follow_note_ramps(int64_t p_position) {
	for (int i = 0; i < active_voice_count; i++) {
		SynthNoteContext *note = active_voices[i]->get_context_ptr();
		if (note != nullptr) {
			note->advance_note_ramps(p_position, 1);
		}
	}
	for (int i = 0; i < tracked_count; i++) {
		SynthVoicePool::MonoState &mono = tracked_pools[i]->mono;
		for (int j = 0; j < mono.held_count; j++) {
			mono.held[j]->advance_note_ramps(p_position, 1);
		}
		for (int j = 0; j < mono.waiting_count; j++) {
			mono.waiting[j].context->advance_note_ramps(p_position, 1);
		}
	}
}

void SynthAudioStreamPlayback::apply_due_events() {
	const int64_t position = mixed_frames.load(std::memory_order_relaxed);
	process_events(position);
	apply_pending_until(position);
}

// The voice is chosen here, on the frame the note starts, from what every voice is
// doing at that frame: mix_chunk() ends a block there.
void SynthAudioStreamPlayback::start_note(const SynthNoteEvent &p_event) {
	if (p_event.pool.is_null() || p_event.context.is_null()) {
		return;
	}
	// Mono and legato: the voice is taken when the note turns out to be on.
	if (p_event.pool->get_voice_mode() != 0 && p_event.pool->get_voice_count() > 0 && track_pool(p_event.pool)) {
		wait_for_note(p_event.pool, p_event.context, -1);
		return;
	}
	bool stolen = false;
	bool limited = false;
	pool_size = p_event.pool->get_voice_count();
	// Under a load limit a note takes a voice as if the polyphony were the ceiling.
	const bool full = limited_at != 0 && count_limited_voices() >= load_limiter.get_ceiling();
	const Ref<SynthVoice> *voice = p_event.pool->choose(stolen, full, limited);
	std::atomic<int64_t> &lost = limited ? shed_notes : stolen_notes;
	if (voice == nullptr) {
		p_event.context->drop();
		lost.fetch_add(1, std::memory_order_relaxed);
		return;
	}
	if (stolen) {
		lost.fetch_add(1, std::memory_order_relaxed);
	}
	parameter_ramps.note_started(p_event.pool->get_id(), (int)(voice - &p_event.pool->get_voice(0)));
	start_voice(*voice, p_event.context);
	// POLY glides from the last note with GLIDE_ALWAYS only.
	if (p_event.pool->get_glide_always() && track_pool(p_event.pool)) {
		wait_for_note(p_event.pool, p_event.context, (int)(voice - &p_event.pool->get_voice(0)));
	}
}

// Drum kits: the notes that start on this frame, and what they cut off. Before
// any voice renders, so that the fade begins on the sample the new hit does.
void SynthAudioStreamPlayback::choke_for_new_notes() {
	SynthVoice *starting[MAX_ACTIVE_VOICES];
	int count = 0;
	for (int i = 0; i < active_voice_count; i++) {
		SynthVoice *voice = active_voices[i].ptr();
		if (voice->choker == nullptr || voice->pool_id == 0) {
			continue;
		}
		const SynthNoteContext *note = voice->get_context_ptr();
		if (note == nullptr || !voice->choker->is_start_due(*note)) {
			continue;
		}
		// The last one asked for first.
		int at = count++;
		while (at > 0 && starting[at - 1]->get_order() < voice->get_order()) {
			starting[at] = starting[at - 1];
			at--;
		}
		starting[at] = voice;
	}
	if (count == 0) {
		return;
	}

	uint32_t struck[MAX_ACTIVE_VOICES];
	for (int i = 0; i < count; i++) {
		// Of two notes on one frame the later one wins.
		uint32_t blocked = 0;
		for (int j = 0; j < i; j++) {
			blocked |= starting[j]->pool_id == starting[i]->pool_id ? struck[j] : 0u;
		}
		struck[i] = starting[i]->choker->start_due_note(starting[i]->get_context_ptr(), blocked);
	}
	for (int i = 0; i < active_voice_count; i++) {
		SynthVoice *voice = active_voices[i].ptr();
		if (voice->choker == nullptr) {
			continue;
		}
		uint32_t groups = 0;
		bool is_new = false;
		for (int j = 0; j < count; j++) {
			is_new = is_new || starting[j] == voice;
			groups |= starting[j]->pool_id == voice->pool_id ? struck[j] : 0u;
		}
		if (!is_new && groups != 0) {
			voice->choker->choke(groups);
		}
	}
}

void SynthAudioStreamPlayback::start_voice(const Ref<SynthVoice> &p_voice, const Ref<SynthNoteContext> &p_context) {
	start_voice(p_voice, p_context, false);
}

void SynthAudioStreamPlayback::start_voice(const Ref<SynthVoice> &p_voice, const Ref<SynthNoteContext> &p_context, bool p_keep_previous) {
	if (!p_voice.is_valid()) {
		return;
	}

	// The voice may already be in the mix (stolen voice, or a voice still
	// ringing out).
	int mixed_at = -1;
	for (int i = 0; i < active_voice_count && mixed_at < 0; i++) {
		if (active_voices[i] == p_voice) {
			mixed_at = i;
		}
	}
	if (mixed_at < 0 && p_voice->get_engine_ptr() != nullptr) {
		// Its last sound ended some time ago, maybe in a playback that stop() or
		// restart_stream() ended: there is nothing left to fade out.
		p_voice->get_engine_ptr()->forget_output();
	}

	p_voice->start(p_context, p_keep_previous);

	if (mixed_at >= 0) {
		// Never add it twice, or it would be processed twice per block. Moved to
		// the end, it counts as the newest voice.
		move_voice_to_end(mixed_at);
		voices_published.store(active_voice_count, std::memory_order_relaxed);
		return;
	}

	if (active_voice_count >= MAX_ACTIVE_VOICES) {
		// Out of mix slots (several pools at once): drop the oldest voice.
		SynthNoteContext *context = active_voices[0]->get_context_ptr();
		if (context != nullptr) {
			context->drop();
		}
		active_voices[0]->reset();
		remove_active_voice_at(0);
	}

	active_voices[active_voice_count++] = p_voice;
	voices_published.store(active_voice_count, std::memory_order_relaxed);
}

void SynthAudioStreamPlayback::move_voice_to_end(int p_index) {
	for (int i = p_index; i < active_voice_count - 1; i++) {
		std::swap(active_voices[i], active_voices[i + 1]);
	}
}

void SynthAudioStreamPlayback::remove_active_voice_at(int p_index) {
	move_voice_to_end(p_index);
	active_voice_count--;
	active_voices[active_voice_count].unref();
	voices_published.store(active_voice_count, std::memory_order_relaxed);
}

int SynthAudioStreamPlayback::_mix(AudioFrame *p_buffer, float p_rate_scale, int p_frames) {
	if (driver_number.load(std::memory_order_relaxed) != 0) {
		// A SynthDriverPlayback renders now; this entry is on its way out.
		for (int i = 0; i < p_frames; i++) {
			p_buffer[i] = AudioFrame();
		}
		return p_frames;
	}
	render(p_buffer, p_rate_scale, p_frames);
	return p_frames;
}

bool SynthAudioStreamPlayback::render_as_driver(uint64_t p_number, AudioFrame *p_buffer, float p_rate_scale, int p_frames) {
	if (p_number != driver_number.load(std::memory_order_relaxed)) {
		return false;
	}
	render(p_buffer, p_rate_scale, p_frames);
	return true;
}

uint64_t SynthAudioStreamPlayback::next_driver() {
	return driver_number.fetch_add(1) + 1;
}

void SynthAudioStreamPlayback::set_host_state(bool p_hosted, float p_gain) {
	follower_gain.store(p_gain, std::memory_order_relaxed);
	if (p_hosted) {
		had_host.store(true, std::memory_order_relaxed);
	} else {
		host_rate.store(1.0f, std::memory_order_relaxed);
		own_silent.store(false);
	}
	hosted.store(p_hosted, std::memory_order_release);
}

// Audio thread. Keeps the block for the host and fades the node's own output.
void SynthAudioStreamPlayback::follow(AudioFrame *p_buffer, int p_frames) {
	// A block too long to keep, which the AudioServer never asks for, stays on
	// the node's own output: heard without a position rather than not at all.
	const bool host = hosted.load(std::memory_order_acquire) && p_frames <= BLOCK_CAPACITY;
	if (p_frames <= BLOCK_CAPACITY) {
		block_serial++;
		for (int i = 0; i < p_frames; i++) {
			block_mono[block_serial & 1][i] = 0.5f * (p_buffer[i].left + p_buffer[i].right);
		}
		block_frames = p_frames;
	}
	own_silent.store(host);

	const float target = host ? 0.0f : 1.0f;
	if (own_gain == 1.0f && target == 1.0f) {
		return;
	}
	const float step = (target - own_gain) / (float)p_frames;
	for (int i = 0; i < p_frames; i++) {
		const float gain = own_gain == target ? target : own_gain + step * (float)(i + 1);
		p_buffer[i].left *= gain;
		p_buffer[i].right *= gain;
	}
	own_gain = target;
}

void SynthAudioStreamPlayback::render(AudioFrame *p_buffer, float p_rate_scale, int p_frames) {
	const ScopedRealtime realtime;
	// The thread belongs to Godot: restored on every exit.
	const ScopedDenormalGuard denormal_guard;
	const bool timed = !offline.load(std::memory_order_relaxed);
	const int64_t begin_nsec = timed ? SynthLoadMeter::now_nsec() : 0;

	// Offline renders are never limited.
	const float limit = timed ? SynthLoadLimit::get() : 0.0f;
	if (limit > 0.0f) {
		begin_limit(limit);
	} else if (limited_at != 0) {
		end_limit();
	}

	const int64_t block_start = mixed_frames.load(std::memory_order_relaxed);
	process_events(block_start);
	if (block_start == 0 && hosted.load(std::memory_order_acquire)) {
		own_gain = 0.0f; // Nothing heard yet: no fade from the node to the host
	}

	double scale = (double)p_rate_scale;
	if (hosted.load(std::memory_order_acquire)) {
		scale *= (double)host_rate.load(std::memory_order_relaxed);
	}
	scale = scale > 0.0 ? CLAMP(scale, 1.0 / 16.0, 16.0) : 1.0; // NaN lands on 1
	pitch_target = scale == 1.0 ? 0.0f : (float)(12.0 * std::log2(scale));

	SynthMacroBlock *values = macros.load(std::memory_order_acquire);
	if (values != nullptr && values->is_empty()) {
		values = nullptr;
	}
	if (values != nullptr) {
		values->take_changes(block_start, sample_rate);
	}

	int done = 0;
	while (done < p_frames) {
		const int64_t position = block_start + done;
		// Asked before this frame's events: with a voice in the mix, or within a
		// master tail of the last sample one put out, a macro glides. Counted in
		// samples, so that the answer does not depend on how the mix is cut up.
		const bool heard = active_voice_count > 0 || (sounded_until > 0 && position - sounded_until < master_bus.get_tail_frames());
		apply_pending_until(position);
		// note_off() called directly on a mono or legato note is taken in here,
		// before update_mono() looks at the note: never while a block of it is
		// being rendered, which the hand-over to a held note must not follow.
		for (int i = 0; i < active_voice_count; i++) {
			SynthNoteContext *context = active_voices[i]->get_context_ptr();
			if (context != nullptr) {
				context->apply_asked_release();
			}
		}
		follow_note_ramps(position); // Before a glide reads a bend
		if (tracked_count > 0) {
			update_mono();
		}
		choke_for_new_notes();
		// Never across a STREAM_STEP-th frame (see SynthNoteContext).
		int frames = MIN((int)(SynthNoteContext::STREAM_STEP - position % SynthNoteContext::STREAM_STEP), p_frames - done);
		if (pending_count > 0) {
			// After apply_pending_until every pending frame is > position, so this is >= 1.
			const int64_t until_next = pending_events[0].frame - position;
			if (until_next < frames) {
				frames = (int)until_next;
			}
		}
		// Ramps: new values for this block, and no further than they hold.
		bool measure_tail = master_changed;
		master_changed = false;
		if (!parameter_ramps.is_empty()) {
			const SynthParameterRamps::Master master = parameter_ramps.update(position);
			// The tail length is a search in some effects, too slow to ask for on every
			// step: at the start and end of a ramp, every TAIL_FRAMES in between, and on
			// every step once the tail is about to run out, so that it cannot end early.
			measure_tail = measure_tail || master == SynthParameterRamps::MASTER_ENDED ||
					(master == SynthParameterRamps::MASTER_MOVING && (parameter_ramps.is_tail_point(position) || master_bus.is_tail_running_out(2 * SynthParameterRamps::BLOCK)));
			if (!parameter_ramps.is_empty()) {
				frames = (int)MIN((int64_t)frames, parameter_ramps.frames_until_change(position));
			}
		}
		if (values != nullptr) {
			const SynthMacroBlock::Change change = values->update(position, !heard);
			// A macro can lengthen a tail, and is measured as a ramp is.
			measure_tail = measure_tail || change == SynthMacroBlock::ARRIVED ||
					(change == SynthMacroBlock::MOVING && (position % SynthParameterRamps::TAIL_FRAMES == 0 || master_bus.is_tail_running_out(2 * SynthMacroBlock::GRID)));
			frames = (int)MIN((int64_t)frames, values->frames_until_change(position));
		}
		if (measure_tail) {
			master_bus.parameters_moved(sample_rate);
		}
		for (int i = 0; i < active_voice_count; i++) {
			if (active_voices[i]->is_gliding(pitch_target)) {
				frames = MIN(frames, PITCH_CHUNK);
				break;
			}
		}
		// A pitch scale ramp holds one pitch for PITCH_RAMP_BLOCK frames of its own
		// count, and ends on its frame.
		float ramped = pitch_ramp.current;
		if (pitch_ramp.ramp_total != 0) {
			const int into = pitch_ramp.ramp_pos % PITCH_RAMP_BLOCK;
			ramped = pitch_ramp.at(-into);
			frames = MIN(frames, MIN(PITCH_RAMP_BLOCK - into, pitch_ramp.ramp_total - pitch_ramp.ramp_pos));
		}
		pitch_ramp_offset = ramped == 1.0f ? 0.0f : (float)(12.0 * std::log2((double)ramped));
		// The same for the ramps of single notes.
		for (int i = 0; i < active_voice_count; i++) {
			SynthNoteContext *note = active_voices[i]->get_context_ptr();
			if (note != nullptr) {
				frames = note->advance_note_ramps(position, frames);
			}
		}
		const bool voiced = active_voice_count > 0;
		mix_chunk(p_buffer + done, frames, position);
		// After the output stage, silent chunks too, so that the level falls.
		if (meter.is_enabled()) {
			meter.feed(p_buffer + done, frames, position, sample_rate);
		}
		if (values != nullptr && voiced) {
			int last = frames - 1;
			while (last >= 0 && mono_mix[last] == 0.0f && !(mixed_sides && (side_left[last] != 0.0f || side_right[last] != 0.0f))) {
				last--;
			}
			if (last >= 0) {
				sounded_until = position + last + 1;
			}
		}
		pitch_ramp.advance(frames);
		done += frames;
	}
	// Every frame this call mixed, silent or not. Kept out of mix_chunk, which
	// returns early on silence.
	mixed_frames.fetch_add(p_frames, std::memory_order_release);
	if (had_host.load(std::memory_order_relaxed)) {
		follow(p_buffer, p_frames);
	}
	if (timed) {
		const int64_t end_nsec = SynthLoadMeter::now_nsec();
		const double seconds = (double)p_frames / (double)sample_rate;
		load_meter.add(begin_nsec, end_nsec, seconds);
		if (limit > 0.0f && seconds > 0.0) {
			follow_limit(limit, end_nsec, (double)(end_nsec - begin_nsec) * 1e-9 / seconds, seconds);
		}
	}
}

int SynthAudioStreamPlayback::get_voice_limit() const {
	return SynthLoadLimit::get() > 0.0f ? voice_limit_published.load(std::memory_order_relaxed) : 0;
}

// Audio thread, before a block: fades out the voices over the ceiling, those a
// steal would take first. Before the block's notes, so every voice has been heard.
void SynthAudioStreamPlayback::begin_limit(float p_limit) {
	// Back after a pause: nothing of the old load says anything.
	if (limited_at != 0 && SynthLoadMeter::now_nsec() - limited_at > SynthLoadMeter::STALE_NSEC) {
		end_limit();
	}
	if (limited_at == 0) {
		return;
	}
	// A voice that waited for its note_on() and has had it now counts as the
	// newest: it goes to the end, so that an older note is shed before it.
	int count = active_voice_count;
	for (int i = 0; i < count;) {
		SynthVoice *voice = active_voices[i].ptr();
		if (voice->is_waiting()) {
			voice->waited = true;
			i++;
		} else if (voice->waited) {
			voice->waited = false;
			voice->set_order(SynthVoicePool::next_order()); // For choose() too
			move_voice_to_end(i);
			count--;
		} else {
			i++;
		}
	}
	const int ceiling = load_limiter.get_ceiling();
	while (count_limited_voices() > ceiling && load_shedding.load(std::memory_order_relaxed)) {
		int chosen = -1;
		int chosen_rank = 3;
		float chosen_key = 0.0f;
		for (int i = 0; i < active_voice_count; i++) {
			const SynthVoice *voice = active_voices[i].ptr();
			if (voice->is_waiting()) {
				continue; // It costs next to nothing, and its note would be lost.
			}
			const int32_t rung = voice->get_rung_frames();
			// Ringing out (the longest first), released (the quietest), held (the oldest).
			const int rank = rung >= 0 ? 0 : (voice->is_released() ? 1 : 2);
			const float key = rank == 0 ? -(float)rung : (rank == 1 ? voice->get_level() : 0.0f);
			if (rank < chosen_rank || (rank == chosen_rank && key < chosen_key)) {
				chosen = i;
				chosen_rank = rank;
				chosen_key = key;
			}
		}
		// note_on() on the main thread can make a voice wait between the count and here.
		if (chosen < 0) {
			break;
		}
		shed_voice(chosen);
	}
}

int SynthAudioStreamPlayback::count_limited_voices() const {
	int count = 0;
	for (int i = 0; i < active_voice_count; i++) {
		count += active_voices[i]->is_waiting() ? 0 : 1;
	}
	return count;
}

void SynthAudioStreamPlayback::end_limit() {
	limited_at = 0;
	load_estimate.reset();
	voice_limit_published.store(0, std::memory_order_relaxed);
}

void SynthAudioStreamPlayback::follow_limit(float p_limit, int64_t p_end_nsec, double p_block_load, double p_block_seconds) {
	if (load_slot < 0) {
		return;
	}
	if (limited_at == 0) {
		load_limiter.reset(synth_load_phase(load_slot));
	}
	limited_at = p_end_nsec;
	const bool exempt = !load_shedding.load(std::memory_order_relaxed);
	const float load = (float)load_estimate.add(p_block_load, p_block_seconds, p_limit);
	SynthLoadLimit::publish(load_slot, load, exempt, p_end_nsec);
	const SynthLoadLimit::Sum sum = SynthLoadLimit::sum(p_end_nsec);
	const int ceiling = load_limiter.update(sum.total, sum.exempt, p_limit, count_limited_voices(),
			pool_size > 0 ? pool_size : MAX_ACTIVE_VOICES, exempt, p_block_seconds);
	voice_limit_published.store(ceiling == SynthLoadLimiter::UNLIMITED ? 0 : ceiling, std::memory_order_relaxed);
}

// Audio thread. The voice is free at once and its note reads as finished, as a
// stolen one does; what it would have played is rendered ahead and faded out.
void SynthAudioStreamPlayback::shed_voice(int p_index) {
	SynthVoice *voice = active_voices[p_index].ptr();
	// A tail still to be heard moves to the front.
	const int left_over = shed_length - shed_pos;
	for (int i = 0; i < MIX_CHUNK; i++) {
		const bool kept = i < left_over;
		shed_mono[i] = kept ? shed_mono[shed_pos + i] : 0.0f;
		shed_left[i] = kept ? shed_left[shed_pos + i] : 0.0f;
		shed_right[i] = kept ? shed_right[shed_pos + i] : 0.0f;
	}
	const int length = CLAMP((int)(SHED_FADE_SECONDS * sample_rate), 1, MIX_CHUNK);
	shed_pos = 0;
	shed_length = MAX(left_over, length);

	float *right = voice->is_stereo() ? voice_right : nullptr;
	voice->render(voice_buffer, length, current_time.load(std::memory_order_relaxed), right);
	bool flush = false;
	const int non_finite = voice->screen(voice_buffer, length, flush, right);
	if (non_finite > 0) {
		non_finite_samples.fetch_add(non_finite, std::memory_order_relaxed);
	}
	if (flush) {
		master_bus.flush();
	}
	for (int i = 0; i < length; i++) {
		// A raised cosine: no corner at either end.
		const float gain = 0.5f + 0.5f * std::cos((float)Math::PI * (float)(i + 1) / (float)length);
		voice_buffer[i] *= gain;
		if (right != nullptr) {
			voice_right[i] *= gain;
		}
	}
	SynthPan &pan = voice->get_pan();
	const bool centred = pan.is_centred(sample_rate);
	if (centred && right == nullptr) {
		for (int i = 0; i < length; i++) {
			shed_mono[i] += voice_buffer[i];
		}
	} else if (right == nullptr) {
		pan.mix(voice_buffer, shed_left, shed_right, length);
	} else if (centred) {
		for (int i = 0; i < length; i++) {
			shed_left[i] += voice_buffer[i];
			shed_right[i] += right[i];
		}
	} else {
		pan.mix_sides(voice_buffer, right, shed_left, shed_right, length);
	}

	AudioStreamGeneratorEngine *engine = voice->get_engine_ptr();
	if (engine != nullptr) {
		engine->reset_realtime(); // Or its echoes come back with the next note
		engine->forget_output();
	}
	voice->reset();
	remove_active_voice_at(p_index);
	shed_notes.fetch_add(1, std::memory_order_relaxed);
}

// Counted in frames: adding up the blocks' lengths rounds differently for each
// way of cutting them.
double SynthAudioStreamPlayback::time_after(int p_frames) const {
	const double time_per_frame = 1.0 / sample_rate;
	return (double)(std::llround(current_time.load(std::memory_order_relaxed) * sample_rate) + p_frames) * time_per_frame;
}

void SynthAudioStreamPlayback::mix_chunk(AudioFrame *p_buffer, int p_frames, int64_t p_position) {
	SynthLevelTap *tap = levels.load(std::memory_order_acquire);
	if (tap != nullptr && tap->is_empty()) {
		tap = nullptr;
	}
	const int64_t step = p_position / SynthNoteContext::STREAM_STEP;
	if (active_voice_count == 0 && shed_pos >= shed_length && !master_bus.is_ringing()) {
		// The time goes on to the end of a step that something was mixed in: a
		// block of STREAM_STEP would not have stopped where the last voice did.
		if (step == mixed_step) {
			current_time.store(time_after(p_frames), std::memory_order_relaxed);
		}
		master_bus.idle(p_frames);
		master_bypassed.store(false, std::memory_order_relaxed);
		if (tap != nullptr) {
			tap->feed(nullptr, nullptr, nullptr, p_frames, p_position, sample_rate);
		}
		// Fill with silence
		for (int i = 0; i < p_frames; i++) {
			p_buffer[i] = AudioFrame(); // Default constructor creates a silent frame
		}
		// A ramp keeps advancing through silence, or a fade-out covering a gap would stall.
		apply_output_stage(p_buffer, p_frames, true);
		return;
	}

	for (int i = 0; i < p_frames; i++) {
		mono_mix[i] = 0.0f;
	}

	// Update current time
	const double time_per_frame = 1.0 / sample_rate;
	const double start = current_time.load(std::memory_order_relaxed);
	const double now = time_after(p_frames);
	current_time.store(now, std::memory_order_relaxed);
	mixed_step = step;

	// How far a gliding note moves towards a new pitch in this chunk.
	const float pitch_step = (float)(1.0 - std::exp(-p_frames / (PITCH_GLIDE_SECONDS * sample_rate)));

	// Process each voice, removing the ones that are completely finished
	const bool voices_playing = active_voice_count > 0 || shed_pos < shed_length;
	int non_finite = 0;
	bool flush_master = false;
	bool panned = false;
	int i = 0;
	while (i < active_voice_count) {
		const Ref<SynthVoice> &voice = active_voices[i];

		if (voice.is_valid()) {
			voice->follow_pitch(pitch_target, pitch_step, pitch_ramp_offset);
			voice->follow_tempo(tempo, p_position, sample_rate);
			if (tap != nullptr) {
				SynthNoteContext *note = voice->get_context_ptr();
				if (note != nullptr) {
					// Also after a note_on() that started its time over.
					const uint32_t restart = note->restarts.load(std::memory_order_acquire);
					if (note->level_map.frame < 0 || note->level_map.restart != restart) {
						note->level_map = { p_position, note->get_absolute_time(), sample_rate, restart };
					}
				}
			}
			float *right = voice->is_stereo() ? voice_right : nullptr;
			voice->render(voice_buffer, p_frames, now, right);
			// Before the sum: one bad voice must not reach the master chain.
			bool flush = false;
			non_finite += voice->screen(voice_buffer, p_frames, flush, right);
			flush_master = flush_master || flush;
			SynthPan &pan = voice->get_pan();
			const bool centred = pan.is_centred(sample_rate);
			if (centred && right == nullptr) {
				for (int j = 0; j < p_frames; j++) {
					mono_mix[j] += voice_buffer[j];
				}
			} else {
				if (!panned) {
					panned = true;
					for (int j = 0; j < p_frames; j++) {
						side_left[j] = 0.0f;
						side_right[j] = 0.0f;
					}
				}
				if (right == nullptr) {
					pan.mix(voice_buffer, side_left, side_right, p_frames);
				} else if (centred) {
					for (int j = 0; j < p_frames; j++) {
						side_left[j] += voice_buffer[j];
						side_right[j] += right[j];
					}
				} else {
					pan.mix_sides(voice_buffer, right, side_left, side_right, p_frames);
				}
			}

			// Keep the voice while it is playing or ringing out
			if (voice->is_active()) {
				i++;
				continue;
			}
		}

		remove_active_voice_at(i);
	}

	if (shed_pos < shed_length) {
		const int count = MIN(p_frames, shed_length - shed_pos);
		if (!panned) {
			panned = true;
			for (int j = 0; j < p_frames; j++) {
				side_left[j] = 0.0f;
				side_right[j] = 0.0f;
			}
		}
		for (int j = 0; j < count; j++) {
			mono_mix[j] += shed_mono[shed_pos + j];
			side_left[j] += shed_left[shed_pos + j];
			side_right[j] += shed_right[shed_pos + j];
		}
		shed_pos += count;
	}

	// A runaway voice has already fed the master effects: drop what they hold.
	if (flush_master) {
		master_bus.flush();
	}

	mixed_sides = panned;

	// Before the master chain reads it; a read lags a chunk behind in any case.
	if (tap != nullptr) {
		tap->feed(mono_mix, panned ? side_left : nullptr, panned ? side_right : nullptr, p_frames, p_position, sample_rate);
		master_bus.get_context_ptr()->level_map = { p_position, start, sample_rate };
	}

	// Master effect chain (or a plain copy to both sides), then the output stage.
	master_bus.follow_tempo({ tempo, start, p_position, sample_rate });
	const int to_step = (int)((SynthNoteContext::STREAM_STEP - (p_position + p_frames) % SynthNoteContext::STREAM_STEP) % SynthNoteContext::STREAM_STEP);
	non_finite += master_bus.process(mono_mix, out_left, out_right, p_frames, start, time_per_frame, voices_playing,
			panned ? side_left : nullptr, panned ? side_right : nullptr, to_step);
	master_bypassed.store(master_bus.is_bypassed(), std::memory_order_relaxed);
	if (non_finite > 0) {
		non_finite_samples.fetch_add(non_finite, std::memory_order_relaxed);
	}
	for (int j = 0; j < p_frames; j++) {
		p_buffer[j].left = out_left[j];
		p_buffer[j].right = out_right[j];
	}

	apply_output_stage(p_buffer, p_frames, false);
}

// Audio thread. Runs after the master bus, so effect tails fade with the output
// gains, and limits after them so the result never passes full scale.
// Advances the running ramps by the chunk's frame count.
void SynthAudioStreamPlayback::apply_output_stage(AudioFrame *p_buffer, int p_frames, bool p_silent) {
	const float headroom = headroom_gain.load(std::memory_order_relaxed);
	const bool soft = soft_clip.load(std::memory_order_relaxed);
	bool ramping = false;
	float steady = 1.0f;
	for (const GainStage &stage : gain_stages) {
		ramping = ramping || stage.ramp_total != 0;
		steady *= stage.current;
	}

	if (!p_silent) {
		int limited = 0;
		for (int j = 0; j < p_frames; j++) {
			float g = steady;
			if (ramping) {
				g = 1.0f;
				for (const GainStage &stage : gain_stages) {
					g *= stage.at(j);
				}
			}
			p_buffer[j].left = OutputStage::limit(p_buffer[j].left, headroom, g, soft, limited);
			p_buffer[j].right = OutputStage::limit(p_buffer[j].right, headroom, g, soft, limited);
		}
		if (limited > 0) {
			clipped_samples.fetch_add(limited, std::memory_order_relaxed);
		}
	}

	for (GainStage &stage : gain_stages) {
		stage.advance(p_frames);
	}
}

bool SynthAudioStreamPlayback::_is_playing() const {
	return active;
}

int SynthAudioStreamPlayback::_get_loop_count() const {
	return 0; // No looping
}

double SynthAudioStreamPlayback::_get_playback_position() const {
	return get_current_time();
}

void SynthAudioStreamPlayback::_seek(double p_time) {
	current_time.store(p_time, std::memory_order_relaxed);
}

void SynthAudioStreamPlayback::_start(double p_from_pos) {
	current_time.store(p_from_pos, std::memory_order_relaxed);
	active = true;
}

void SynthAudioStreamPlayback::_stop() {
	active = false;
	// Release all voices
	release_all_voices();
}

bool SynthAudioStreamPlayback::add_voice(const Ref<SynthVoice> &p_voice, const Ref<SynthNoteContext> &p_context, int64_t p_frame) {
	if (!p_voice.is_valid()) {
		return false;
	}

	SynthNoteEvent event;
	event.type = SynthNoteEvent::START_VOICE;
	event.voice = p_voice;
	event.context = p_context;
	event.frame = p_frame;
	return push_event(event);
}

bool SynthAudioStreamPlayback::queue_silence(int64_t p_frame) {
	SynthNoteEvent event;
	event.type = SynthNoteEvent::SILENCE;
	event.frame = p_frame;
	return push_event(event);
}

bool SynthAudioStreamPlayback::release_all_voices(int64_t p_frame) {
	SynthNoteEvent event;
	event.type = SynthNoteEvent::RELEASE_ALL;
	event.frame = p_frame;
	return push_event(event);
}

SynthNoteEvent SynthAudioStreamPlayback::master_chain_event(const Ref<EffectChain> &p_source, int64_t p_frame, int64_t p_fade_frames) {
	SynthNoteEvent event;
	event.type = SynthNoteEvent::SET_MASTER_CHAIN;
	float tail_seconds = 0.0f;
	event.chain = SynthMasterBus::prepare_chain(p_source, sample_rate, tail_seconds);
	event.value = tail_seconds;
	event.frame = p_frame;
	event.ramp_frames = (int32_t)CLAMP(p_fade_frames, (int64_t)0, (int64_t)INT32_MAX);
	synth_bind_macros(event.chain, macro_owner);
	synth_bind_levels(event.chain, level_owner);

	std::unique_lock<std::mutex> lock = lock_producers();
	event.chain_number = ++chain_numbers;
	const int64_t now = mixed_frames.load(std::memory_order_relaxed);
	const int64_t from = MAX(p_frame, now);
	// Those before the one in use now are done with.
	while (queued_chains.size() > 1 && queued_chains[1].frame <= now) {
		queued_chains.erase(queued_chains.begin());
	}
	while (p_frame < 0 && !queued_chains.empty() && queued_chains.back().frame > now) {
		queued_chains.pop_back(); // Scheduled, and replaced by this one
	}
	auto at = queued_chains.end();
	while (at != queued_chains.begin() && (at - 1)->frame > from) {
		--at;
	}
	queued_chains.insert(at, QueuedChain{ from, event.chain_number, event.chain, p_source, {} });
	return event;
}

bool SynthAudioStreamPlayback::set_master_effect_chain(const Ref<EffectChain> &p_source, int64_t p_frame, int64_t p_fade_frames) {
	{
		// Before the chain is prepared and takes over the parameter names.
		std::unique_lock<std::mutex> lock = lock_producers();
		if (get_free_ring_slots() - RELEASE_RESERVE < 1 || (p_frame >= 0 && get_free_pending_slots() - RELEASE_RESERVE < 1)) {
			count_refused(1);
			return false;
		}
	}
	const SynthNoteEvent event = master_chain_event(p_source, p_frame, p_fade_frames);
	if (!push_events(&event, 1)) {
		std::unique_lock<std::mutex> lock = lock_producers();
		for (auto entry = queued_chains.begin(); entry != queued_chains.end(); ++entry) {
			if (entry->number == event.chain_number) {
				queued_chains.erase(entry);
				break;
			}
		}
		return false;
	}
	return true;
}

SynthAudioStreamPlayback::QueuedChain *SynthAudioStreamPlayback::chain_on(int64_t p_frame) {
	const int64_t frame = MAX(p_frame, mixed_frames.load(std::memory_order_relaxed));
	for (auto entry = queued_chains.rbegin(); entry != queued_chains.rend(); ++entry) {
		if (entry->frame <= frame) {
			return &*entry;
		}
	}
	return nullptr;
}

bool SynthAudioStreamPlayback::get_master_source(Ref<EffectChain> &r_source) {
	std::unique_lock<std::mutex> lock = lock_producers();
	const QueuedChain *queued = chain_on(-1);
	if (queued == nullptr) {
		return false;
	}
	r_source = queued->source;
	return true;
}

std::shared_ptr<SynthParameterSet> SynthAudioStreamPlayback::master_parameter_set(const String &p_name, int64_t p_frame) {
	std::unique_lock<std::mutex> lock = lock_producers();
	QueuedChain *queued = chain_on(p_frame);
	if (queued == nullptr) {
		return nullptr;
	}
	for (const auto &entry : queued->sets) {
		if (entry.first == p_name) {
			return entry.second;
		}
	}
	const Ref<EffectChain> &queued_chain = queued->chain;
	int index = 0;
	String param_name;
	if (queued_chain.is_null() || !AudioStreamGeneratorEngine::parse_effect_name(p_name, index, param_name)) {
		return nullptr;
	}
	const TypedArray<SynthAudioEffect> effects = queued_chain->get_effects();
	if (index >= effects.size()) {
		return nullptr;
	}
	const Ref<SynthAudioEffect> effect = effects[index];
	// A master chain plays no notes: nothing for ".note" or for a value that
	// is read when a note starts.
	const auto target_in = [&param_name](const Ref<SynthAudioEffect> &p_effect) {
		if (p_effect.is_null() || param_name.ends_with(".note")) {
			return SynthTarget();
		}
		const SynthTarget target = AudioStreamGeneratorEngine::resolve_target_in(
				[&p_effect](const String &p_param) { return p_effect->get_parameter(p_param); }, param_name);
		return target.next_note_only ? SynthTarget() : target;
	};
	const SynthTarget left = target_in(effect);
	if (!left.is_valid()) {
		return nullptr;
	}
	std::shared_ptr<SynthParameterSet> set = std::make_shared<SynthParameterSet>();
	set->chain = queued->number;
	set->geometric = param_name == "cutoff";
	set->parameters.push_back(left);
	const Ref<SynthAudioEffect> right = queued_chain->get_right_copy(index);
	if (right.is_valid()) {
		set->parameters.push_back(target_in(right));
	}
	queued->sets.emplace_back(p_name, set);
	return set;
}

int SynthAudioStreamPlayback::get_active_voice_count() const {
	return voices_published.load(std::memory_order_relaxed);
}

} // namespace godot
