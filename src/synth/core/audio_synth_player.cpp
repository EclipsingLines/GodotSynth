#include "audio_synth_player.h"
#include "synth_live.h"
#include "../effects/effect_chain.h"
#include "../va/va_synth_configuration.h"
#include "audio_stream_generator_engine.h"
#include "engine_factory.h"
#include "modulated_parameter.h"
#include "output_stage_report.h"
#include "synth_audio_stream_playback.h"
#include "synth_configuration.h"
#include "synth_speaker.h"
#include "synth_voice.h"
#include <godot_cpp/classes/audio_server.hpp>
#include <godot_cpp/classes/engine.hpp>
#include <godot_cpp/classes/time.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/callable_method_pointer.hpp>
#include <godot_cpp/variant/utility_functions.hpp>
#include <utility>
#include <vector>

namespace godot {

void AudioSynthPlayer::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_configuration", "config"), &AudioSynthPlayer::set_configuration);
	ClassDB::bind_method(D_METHOD("get_configuration"), &AudioSynthPlayer::get_configuration);

	ClassDB::bind_method(D_METHOD("get_context"), &AudioSynthPlayer::get_context);
	ClassDB::bind_method(D_METHOD("get_mixed_frames"), &AudioSynthPlayer::get_mixed_frames);
	ClassDB::bind_method(D_METHOD("get_dsp_load"), &AudioSynthPlayer::get_dsp_load);
	ClassDB::bind_method(D_METHOD("get_dsp_load_peak"), &AudioSynthPlayer::get_dsp_load_peak);
	ClassDB::bind_method(D_METHOD("get_active_voice_count"), &AudioSynthPlayer::get_active_voice_count);
	ClassDB::bind_method(D_METHOD("get_stats"), &AudioSynthPlayer::get_stats);
	ClassDB::bind_method(D_METHOD("get_late_event_count"), &AudioSynthPlayer::get_late_event_count);
	ClassDB::bind_method(D_METHOD("get_stolen_note_count"), &AudioSynthPlayer::get_stolen_note_count);
	ClassDB::bind_method(D_METHOD("get_shed_note_count"), &AudioSynthPlayer::get_shed_note_count);
	ClassDB::bind_method(D_METHOD("get_clipped_sample_count"), &AudioSynthPlayer::get_clipped_sample_count);
	ClassDB::bind_method(D_METHOD("get_non_finite_sample_count"), &AudioSynthPlayer::get_non_finite_sample_count);
	ClassDB::bind_method(D_METHOD("is_master_chain_bypassed"), &AudioSynthPlayer::is_master_chain_bypassed);
	ClassDB::bind_method(D_METHOD("get_free_event_slots"), &AudioSynthPlayer::get_free_event_slots);
	ClassDB::bind_method(D_METHOD("schedule_note", "note", "velocity", "on_frame", "off_frame", "controls"), &AudioSynthPlayer::schedule_note, DEFVAL(Dictionary()));
	ClassDB::bind_method(D_METHOD("crossfade_master_effects", "chain", "seconds"), &AudioSynthPlayer::crossfade_master_effects, DEFVAL(1.0f));
	ClassDB::bind_method(D_METHOD("schedule_master_effects", "chain", "frame", "fade_frames"), &AudioSynthPlayer::schedule_master_effects, DEFVAL(0));
	ClassDB::bind_method(D_METHOD("get_master_effects"), &AudioSynthPlayer::get_master_effects);
	ClassDB::bind_method(D_METHOD("schedule_parameter", "name", "value", "frame"), &AudioSynthPlayer::schedule_parameter);
	ClassDB::bind_method(D_METHOD("schedule_parameter_ramp", "name", "value", "frame", "ramp_frames"), &AudioSynthPlayer::schedule_parameter_ramp);
	ClassDB::bind_method(D_METHOD("schedule_gain_ramp", "gain", "frame", "ramp_frames", "stage"), &AudioSynthPlayer::schedule_gain_ramp, DEFVAL(0));
	ClassDB::bind_method(D_METHOD("get_ramp_overflow_count"), &AudioSynthPlayer::get_ramp_overflow_count);
	ClassDB::bind_method(D_METHOD("has_parameter", "name"), &AudioSynthPlayer::has_parameter);
	ClassDB::bind_method(D_METHOD("schedule_pitch_scale_ramp", "scale", "frame", "ramp_frames"), &AudioSynthPlayer::schedule_pitch_scale_ramp);
	ClassDB::bind_method(D_METHOD("schedule_silence", "frame"), &AudioSynthPlayer::schedule_silence, DEFVAL(-1));
	ClassDB::bind_method(D_METHOD("restart_stream"), &AudioSynthPlayer::restart_stream);
	ClassDB::bind_method(D_METHOD("play_note_on_context", "context", "note", "velocity"), &AudioSynthPlayer::play_note_on_context);
	ClassDB::bind_method(D_METHOD("play_note_off_context", "context"), &AudioSynthPlayer::play_note_off_context);
	ClassDB::bind_method(D_METHOD("schedule_note_expression", "context", "slot", "value", "frame", "ramp_frames"), &AudioSynthPlayer::schedule_note_expression, DEFVAL(-1), DEFVAL(0));
	ClassDB::bind_method(D_METHOD("schedule_note_bend", "context", "semitones", "frame", "ramp_frames"), &AudioSynthPlayer::schedule_note_bend, DEFVAL(-1), DEFVAL(0));
	ClassDB::bind_method(D_METHOD("stop_all_notes"), &AudioSynthPlayer::stop_all_notes);
	ClassDB::bind_method(D_METHOD("schedule_release_all", "frame"), &AudioSynthPlayer::schedule_release_all, DEFVAL(-1));

	ClassDB::bind_method(D_METHOD("set_parameter", "name", "value"), &AudioSynthPlayer::set_parameter);

	ClassDB::bind_method(D_METHOD("set_macro", "name", "value"), &AudioSynthPlayer::set_macro);
	ClassDB::bind_method(D_METHOD("get_macro", "name"), &AudioSynthPlayer::get_macro);
	ClassDB::bind_method(D_METHOD("has_macro", "name"), &AudioSynthPlayer::has_macro);
	ClassDB::bind_method(D_METHOD("get_macro_names"), &AudioSynthPlayer::get_macro_names);
	ClassDB::bind_method(D_METHOD("schedule_macro", "name", "value", "frame"), &AudioSynthPlayer::schedule_macro);

	_bind_tempo_methods();

	ClassDB::bind_method(D_METHOD("set_tuning", "tuning"), &AudioSynthPlayer::set_tuning);
	ClassDB::bind_method(D_METHOD("get_tuning"), &AudioSynthPlayer::get_tuning);

	// Add polyphony property
	ClassDB::bind_method(D_METHOD("set_polyphony", "polyphony"), &AudioSynthPlayer::set_polyphony);
	ClassDB::bind_method(D_METHOD("get_polyphony"), &AudioSynthPlayer::get_polyphony);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "polyphony", PROPERTY_HINT_RANGE, "1,32,1"),
			"set_polyphony", "get_polyphony");

	ClassDB::bind_method(D_METHOD("set_steal_policy", "policy"), &AudioSynthPlayer::set_steal_policy);
	ClassDB::bind_method(D_METHOD("get_steal_policy"), &AudioSynthPlayer::get_steal_policy);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "steal_policy", PROPERTY_HINT_ENUM, "Quietest,Oldest,Drop New"),
			"set_steal_policy", "get_steal_policy");
	BIND_ENUM_CONSTANT(STEAL_QUIETEST);
	BIND_ENUM_CONSTANT(STEAL_OLDEST);
	BIND_ENUM_CONSTANT(STEAL_DROP_NEW);

	ClassDB::bind_method(D_METHOD("set_load_shedding", "enabled"), &AudioSynthPlayer::set_load_shedding);
	ClassDB::bind_method(D_METHOD("is_load_shedding"), &AudioSynthPlayer::is_load_shedding);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "load_shedding"), "set_load_shedding", "is_load_shedding");

	ClassDB::bind_method(D_METHOD("set_meter_enabled", "enabled"), &AudioSynthPlayer::set_meter_enabled);
	ClassDB::bind_method(D_METHOD("is_meter_enabled"), &AudioSynthPlayer::is_meter_enabled);
	ClassDB::bind_method(D_METHOD("set_meter_release_ms", "ms"), &AudioSynthPlayer::set_meter_release_ms);
	ClassDB::bind_method(D_METHOD("get_meter_release_ms"), &AudioSynthPlayer::get_meter_release_ms);
	ClassDB::bind_method(D_METHOD("get_level"), &AudioSynthPlayer::get_level);
	ClassDB::bind_method(D_METHOD("get_peak"), &AudioSynthPlayer::get_peak);
	ClassDB::bind_method(D_METHOD("get_band_level", "band"), &AudioSynthPlayer::get_band_level);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "meter_enabled"), "set_meter_enabled", "is_meter_enabled");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "meter_release_ms", PROPERTY_HINT_RANGE, "0,1000,1,or_greater,suffix:ms"), "set_meter_release_ms", "get_meter_release_ms");
	BIND_ENUM_CONSTANT(BAND_LOW);
	BIND_ENUM_CONSTANT(BAND_MID);
	BIND_ENUM_CONSTANT(BAND_HIGH);

	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "configuration", PROPERTY_HINT_RESOURCE_TYPE, "SynthConfiguration"), "set_configuration", "get_configuration");
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "tuning", PROPERTY_HINT_RESOURCE_TYPE, "SynthTuning"), "set_tuning", "get_tuning");

	_bind_host_methods();
}

AudioSynthPlayer::AudioSynthPlayer() :
		sample_rate(44100.0f) {
	// Create the audio stream
	stream.instantiate();
	sample_rate = AudioServer::get_singleton()->get_mix_rate();
	stream->set_mix_rate(sample_rate);
	// A generated stream has no samples. On the web the project's default is to
	// play samples, and Godot warns on every play() before it streams anyway.
	set_playback_type(AudioServer::PLAYBACK_TYPE_STREAM);

	// Connect to AudioServer signals to update bus options when they change
	AudioServer::get_singleton()->connect("bus_layout_changed", Callable(this, "notify_property_list_changed"));
	AudioServer::get_singleton()->connect("bus_renamed", Callable(this, "notify_property_list_changed").unbind(3));
}

AudioSynthPlayer::~AudioSynthPlayer() {
	// Disconnect from AudioServer signals
	if (AudioServer::get_singleton()) {
		AudioServer::get_singleton()->disconnect("bus_layout_changed", Callable(this, "notify_property_list_changed"));
		AudioServer::get_singleton()->disconnect("bus_renamed", Callable(this, "notify_property_list_changed").unbind(3));
	}
}

void AudioSynthPlayer::_ready() {
	// A game run from the editor takes the editor's edits of sounds.
	SynthLive::attach();

	// Set the stream when the node enters the tree
	set_stream(stream);

	play();

	// Get the playback interface after starting playback
	playback.unref();
	ensure_playback();

	// Initialize the voice pool
	initialize_voice_pool();

	update_host();
}

void AudioSynthPlayer::_process(double delta) {
	// Frees what finished notes and replaced voice pools still hold.
	if (playback.is_valid() && Time::get_singleton()->get_ticks_msec() - collected_at_msec >= 1000) {
		collected_at_msec = Time::get_singleton()->get_ticks_msec();
		playback->collect();
	}

	follow_play();
	if (replaced_playback.is_valid() && Time::get_singleton()->get_ticks_msec() - replaced_at_msec >= STOP_GRACE_MSEC && has_mixed_since(replaced_at_msec)) {
		abandon_replaced();
	}

	// A stopped stream drops its notes: they read as finished, also when nothing
	// plays them again. Not at once, so that Godot can fade the playback out.
	if (playback.is_valid() && !playback->is_abandoned() && !is_playing() && !get_stream_paused()) {
		const uint64_t now = Time::get_singleton()->get_ticks_msec();
		if (stopped_at_msec == 0) {
			stopped_at_msec = now;
		} else if (now - stopped_at_msec >= STOP_GRACE_MSEC && has_mixed_since(stopped_at_msec)) {
			release_playback();
		}
	} else {
		stopped_at_msec = 0;
	}

	// Try to get the playback interface if it's not already set
	if ((!playback.is_valid() || playback->is_abandoned()) && is_playing()) {
		acquire_playback();
	}

	// Without a host there is nothing to keep up: the setters have seen to it.
	if (has_host_setting()) {
		update_host();
	}
}

bool AudioSynthPlayer::has_mixed_since(uint64_t p_msec) {
	// Read first: if this thread is held up in between, the answer is no, and is asked again.
	const double passed_msec = (double)(Time::get_singleton()->get_ticks_msec() - p_msec);
	const double since_mix_msec = AudioServer::get_singleton()->get_time_since_last_mix() * 1000.0;
	// One less: the ticks are cut to whole milliseconds.
	return since_mix_msec < passed_msec - 1.0;
}

void AudioSynthPlayer::release_playback() {
	// Godot mixes a stopped playback once more to fade it out. Under the lock
	// the audio thread is not mixing, and afterwards the old playback holds no
	// voice or note, so the pool can be reset.
	AudioServer *server = AudioServer::get_singleton();
	server->lock();
	if (playback.is_valid()) {
		playback->abandon();
	}
	for (int i = 0; voice_pool.is_valid() && i < voice_pool->get_voice_count(); i++) {
		voice_pool->get_voice(i)->reset();
	}
	server->unlock();
}

void AudioSynthPlayer::abandon_replaced() {
	if (replaced_playback.is_valid()) {
		AudioServer *server = AudioServer::get_singleton();
		server->lock();
		replaced_playback->abandon(); // Its notes read as finished
		server->unlock();
		replaced_playback.unref();
	}
}

const SynthAudioStreamPlayback *AudioSynthPlayer::stream_synth() const {
	AudioSynthPlayer *self = const_cast<AudioSynthPlayer *>(this); // Both only read
	if (!self->has_stream_playback()) {
		return nullptr;
	}
	const Ref<AudioStreamPlayback> current = self->get_stream_playback();
	const SynthDriverPlayback *driver = Object::cast_to<SynthDriverPlayback>(current.ptr());
	return driver != nullptr ? driver->source.ptr() : Object::cast_to<SynthAudioStreamPlayback>(current.ptr());
}

void AudioSynthPlayer::renew_level_tap() {
	level_tap = std::make_shared<SynthLevelTap>();
	for (int i = 0; voice_pool.is_valid() && i < voice_pool->get_voice_count(); i++) {
		synth_bind_levels(voice_pool->get_voice(i)->get_engine(), level_tap);
	}
	warn_if_level_tap_full();
}

void AudioSynthPlayer::warn_if_level_tap_full() {
	// A stopped playback's tap is about to be replaced.
	const bool full = level_tap->has_refused() ||
			(playback.is_valid() && (is_playing() || get_stream_paused()) && playback->is_level_tap_full());
	if (full && !warned_level_tap_full) {
		warned_level_tap_full = true;
		UtilityFunctions::push_warning("AudioSynthPlayer: more than 32 different SynthLevelModSource settings (follow, attack_ms, release_ms) since the stream started; further ones read min_value. restart_stream() starts over.");
	}
}

void AudioSynthPlayer::follow_play() {
	if (playback.is_null()) {
		return;
	}
	const SynthAudioStreamPlayback *synth = stream_synth();
	if (synth == nullptr || synth == playback.ptr()) {
		return;
	}
	abandon_replaced(); // Two play() in a row
	replaced_playback = playback;
	replaced_playback->retire(); // Or the totals count the player twice
	replaced_at_msec = Time::get_singleton()->get_ticks_msec();
	// It goes on feeding and reading the tap it has.
	level_tap = std::make_shared<SynthLevelTap>();
	// The one before fades out with its own voices. It hands on the macro values
	// now: its abandon() comes later and must not end the new one's glides.
	AudioServer *server = AudioServer::get_singleton();
	server->lock();
	playback->release_macros();
	server->unlock();
	initialize_voice_pool();
	acquire_playback();
}

void AudioSynthPlayer::acquire_playback() {
	Ref<AudioStreamPlayback> stream_playback = get_stream_playback();
	if (stream_playback.is_valid()) {
		SynthDriverPlayback *driver = Object::cast_to<SynthDriverPlayback>(stream_playback.ptr());
		playback = driver != nullptr ? driver->source : Ref<SynthAudioStreamPlayback>(Object::cast_to<SynthAudioStreamPlayback>(stream_playback.ptr()));
		if (playback.is_valid()) {
			playback->set_macro_block(macro_block);
			playback->set_level_tap(level_tap);
			playback->set_load_shedding(load_shedding);
			sync_meter();
			// A new playback starts without a master chain or output settings.
			playback->set_tuning_slot(tuning_slot);
			sync_master_chain();
			sync_output_stage();
			// Beat 0 is frame 0 of a new playback.
			if (tempo != SynthTempo::DEFAULT_BPM) {
				send_tempo(tempo, 0, 0.0);
			}
			sync_host();
		}
	}
}

void AudioSynthPlayer::sync_meter() {
	if (playback.is_valid()) {
		playback->set_meter_release_ms(meter_release_ms);
		playback->set_meter_enabled(meter_enabled);
	}
}

void AudioSynthPlayer::set_meter_enabled(bool p_enabled) {
	meter_enabled = p_enabled;
	sync_meter();
}

void AudioSynthPlayer::set_meter_release_ms(float p_ms) {
	// Written so that NaN lands on 0.
	meter_release_ms = p_ms > 0.0f ? MIN(p_ms, 60000.0f) : 0.0f;
	sync_meter();
}

float AudioSynthPlayer::read_meter(int p_value) const {
	if (playback.is_null() || playback->is_abandoned() || !is_playing() || get_stream_paused() ||
			stream_synth() != playback.ptr()) { // play() in this frame: not the old sound
		return 0.0f;
	}
	switch (p_value) {
		case SynthMeter::LEVEL:
			return playback->get_level();
		case SynthMeter::PEAK:
			return playback->get_peak();
		default:
			return playback->get_band_level(p_value - SynthMeter::LOW);
	}
}

float AudioSynthPlayer::get_band_level(MeterBand p_band) const {
	ERR_FAIL_INDEX_V_MSG((int)p_band, 3, 0.0f, "AudioSynthPlayer: unknown band.");
	return read_meter(SynthMeter::LOW + (int)p_band);
}

void AudioSynthPlayer::sync_master_chain() {
	if (!playback.is_valid()) {
		return;
	}
	send_master_chain(get_master_effects(), -1, 0);
}

bool AudioSynthPlayer::send_master_chain(const Ref<EffectChain> &p_chain, int64_t p_frame, int64_t p_fade_frames) {
	if (!playback->set_master_effect_chain(p_chain, p_frame, p_fade_frames)) {
		UtilityFunctions::push_warning("AudioSynthPlayer: note event queue is full, master effect chain not updated.");
		return false;
	}
	warn_if_level_tap_full();
	if (p_frame < 0 && get_stream_paused()) {
		// Taken in now, or a change asked for every frame would fill the queue.
		AudioServer *server = AudioServer::get_singleton();
		server->lock();
		if (!playback->is_abandoned()) {
			playback->apply_due_events();
		}
		server->unlock();
	}
	return true;
}

bool AudioSynthPlayer::has_live_playback() const {
	// stream_synth(): after play() in this frame the old one does not count. The
	// new one's chain is then copied from what set_parameter() stores here.
	return playback.is_valid() && !playback->is_abandoned() && (is_playing() || get_stream_paused()) && stream_synth() == playback.ptr();
}

// Not get_master_effects() while a scheduled change waits.
Ref<EffectChain> AudioSynthPlayer::master_effects_in_use() const {
	Ref<EffectChain> source;
	if (has_live_playback() && playback->get_master_source(source)) {
		return source;
	}
	return get_master_effects();
}

Ref<EffectChain> AudioSynthPlayer::get_master_effects() const {
	if (master_overridden) {
		return master_override;
	}
	return configuration.is_valid() ? configuration->get_master_effect_chain() : Ref<EffectChain>();
}

void AudioSynthPlayer::crossfade_master_effects(const Ref<EffectChain> &p_chain, float p_seconds) {
	if (OutputStage::reject_non_finite(p_seconds, "seconds")) {
		return;
	}
	// Stopped or never started: the next playback begins with this chain.
	if (playback.is_valid() && !playback->is_abandoned()) {
		const double seconds = CLAMP((double)p_seconds, 0.0, 600.0);
		if (!send_master_chain(p_chain, -1, (int64_t)Math::round(seconds * playback->get_sample_rate()))) {
			return;
		}
	}
	master_override = p_chain;
	master_overridden = true;
}

bool AudioSynthPlayer::schedule_master_effects(const Ref<EffectChain> &p_chain, int64_t p_frame, int64_t p_fade_frames) {
	ERR_FAIL_COND_V_MSG(p_frame < 0, false, "AudioSynthPlayer: frame must be >= 0.");
	if (!ensure_playback()) {
		UtilityFunctions::push_warning("AudioSynthPlayer: no playback, master effects dropped.");
		return false;
	}
	if (!send_master_chain(p_chain, p_frame, p_fade_frames)) {
		return false;
	}
	master_override = p_chain;
	master_overridden = true;
	return true;
}

void AudioSynthPlayer::sync_output_stage() {
	if (!playback.is_valid()) {
		return;
	}
	if (configuration.is_valid()) {
		playback->set_output_stage(configuration->get_soft_clip(), configuration->get_headroom_db());
	} else {
		playback->set_output_stage(false, 0.0f);
	}
}

bool AudioSynthPlayer::_set(const StringName &p_name, const Variant &p_value) {
	if (p_name == StringName("bus")) {
		requested_bus = p_value;
	}
	return false;
}

void AudioSynthPlayer::on_configuration_changed() {
	macro_block->declare(configuration);
	sync_output_stage();
	sync_voice_settings();
	// Engines already in the pool; new ones copy it when they are made.
	for (int i = 0; voice_pool.is_valid() && i < voice_pool->get_voice_count(); i++) {
		const Ref<SynthVoice> &voice = voice_pool->get_voice(i);
		if (voice->get_engine().is_valid()) {
			voice->get_engine()->set_reset_phase_on_note(configuration.is_valid() && configuration->get_reset_phase_on_note());
			if (configuration.is_valid()) {
				voice->get_engine()->set_note_variation(configuration->get_vary_pitch(), configuration->get_vary_volume(), configuration->get_vary_tone());
			}
		}
	}
}

void AudioSynthPlayer::set_configuration(const Ref<SynthConfiguration> &p_config) {
	const Callable on_changed = callable_mp(this, &AudioSynthPlayer::on_configuration_changed);
	if (configuration.is_valid() && configuration->is_connected("changed", on_changed)) {
		configuration->disconnect("changed", on_changed);
	}
	const StringName previous_output_bus = configuration.is_valid() ? StringName(configuration->get_output_bus()) : StringName();
	configuration = p_config;
	// A configuration brings its own master effects.
	master_overridden = false;
	master_override.unref();
	if (configuration.is_valid()) {
		configuration->connect("changed", on_changed);
	}

	// Stop all current voices when configuration changes
	stop_all_notes();

	// Slots are never given back, and a stopped player needs none of the old ones.
	if (!is_playing() && !get_stream_paused()) {
		level_tap = std::make_shared<SynthLevelTap>();
	}

	// Before any voice or chain is connected to the values.
	macro_block->declare(configuration);

	// Set the output bus if specified in the configuration, unless the user
	// has given the player a bus of their own. get_bus() reads "Master" for a
	// bus that does not exist, which can be the one this player took earlier
	// (since removed: follow on) or one the user set ahead of adding it (keep).
	// A saved scene writes the configuration's bus back to `bus`, so a value equal
	// to the previous configuration's output_bus does not count as the user's.
	AudioServer *server = AudioServer::get_singleton();
	const StringName current_bus = get_bus();
	const bool on_master = current_bus == StringName("Master");
	const bool follows = current_bus == configured_bus || (on_master && server->get_bus_index(configured_bus) < 0);
	const bool awaits_bus = on_master && !requested_bus.is_empty() && requested_bus != StringName("Master") && requested_bus != configured_bus && requested_bus != previous_output_bus && server->get_bus_index(requested_bus) < 0;
	if (configuration.is_valid() && follows && !awaits_bus) {
		String bus_name = configuration->get_output_bus();
		// Validate that the bus exists
		bool bus_found = false;
		for (int i = 0; i < AudioServer::get_singleton()->get_bus_count(); i++) {
			if (AudioServer::get_singleton()->get_bus_name(i) == bus_name) {
				bus_found = true;
				break;
			}
		}
		// If bus not found, default to "Master"
		configured_bus = bus_found ? bus_name : String("Master");
		set_bus(configured_bus);
		// Whatever was written to `bus` before is overridden now.
		requested_bus = StringName();
	}

	sync_master_chain();
	sync_output_stage();

	// Reinitialize the voice pool with the new configuration
	initialize_voice_pool(false);
}

Ref<SynthConfiguration> AudioSynthPlayer::get_configuration() const {
	return configuration;
}

void AudioSynthPlayer::set_polyphony(int p_polyphony) {
	polyphony = Math::clamp(p_polyphony, 1, 32);
	initialize_voice_pool();
}

int AudioSynthPlayer::get_polyphony() const {
	return polyphony;
}

void AudioSynthPlayer::set_steal_policy(StealPolicy p_policy) {
	ERR_FAIL_INDEX_MSG((int)p_policy, 3, "AudioSynthPlayer: unknown steal_policy.");
	steal_policy = p_policy;
	if (voice_pool.is_valid()) {
		voice_pool->set_steal_policy(steal_policy);
	}
}

void AudioSynthPlayer::initialize_voice_pool(bool p_read_macros) {
	// A new pool. Notes already queued or sounding keep the one they were made
	// for, which the playback holds until they are over.
	if (p_read_macros) {
		macro_block->declare(configuration);
	}
	voice_pool.instantiate();
	voice_pool->set_steal_policy(steal_policy);
	sync_voice_settings();

	for (int i = 0; i < polyphony; i++) {
		Ref<SynthVoice> voice;
		voice.instantiate();

		// If we have a configuration, create an engine for this voice
		if (configuration.is_valid()) {
			Ref<AudioStreamGeneratorEngine> engine = EngineFactory::create_engine_from_config(configuration);
			if (engine.is_valid()) {
				engine->set_sample_rate(sample_rate);
				synth_bind_macros(engine, macro_block);
				synth_bind_levels(engine, level_tap);
				voice->set_engine(engine);
			}
		}

		voice_pool->add_voice(voice);
	}
	warn_if_level_tap_full();
}

void AudioSynthPlayer::sync_voice_settings() {
	if (voice_pool.is_valid() && configuration.is_valid()) {
		voice_pool->set_voice_settings(configuration->get_voice_mode(), configuration->get_glide_time(), configuration->get_glide_mode());
	}
}

bool AudioSynthPlayer::ensure_voice_pool() {
	if (voice_pool.is_null() || voice_pool->get_voice(0)->get_engine().is_null()) {
		initialize_voice_pool();
	}
	return voice_pool->get_voice(0)->get_engine().is_valid();
}

bool AudioSynthPlayer::ensure_playback() {
	// AudioStreamPlayer::play() creates a new playback, so re-fetch it after
	// (re)starting the stream. A paused player reports is_playing() == false, and
	// play() would give it a second, running playback with its clock back at 0.
	if (!is_playing() && !get_stream_paused()) {
		release_playback();
		renew_level_tap();
		play();
		playback.unref();
	}

	follow_play();
	if (!playback.is_valid() || playback->is_abandoned()) {
		acquire_playback();
	}

	return playback.is_valid();
}

Ref<SynthNoteContext> AudioSynthPlayer::prepare_note() {
	// Every note gets a fresh context. The audio thread attaches it to a voice
	// (START_NOTE event), so the caller can configure it and call note_on()
	// right away without racing the mixer.
	hand_over_host_pitch();
	Ref<SynthNoteContext> context;
	context.instantiate();

	double current_time = playback->get_current_time();
	context->set_absolute_time(current_time);
	context->set_note_time(0.0);
	context->set_note_on_time(current_time);
	context->set_note_state(SynthNoteContext::NOTE_STATE_READY);

	// Unique per note. This used to be Time::get_ticks_msec(), which gave
	// every note started in the same millisecond the same id, and the voice
	// map then kept only the last of them (issue #1).
	context->set_voice_id(next_voice_id++);
	context->set_player_id(get_instance_id());
	context->set_releases_wait(voice_pool->get_voice_mode() != 0);

	return context;
}

Ref<SynthNoteContext> AudioSynthPlayer::get_context() {
	if (!configuration.is_valid() || !ensure_playback() || !ensure_voice_pool()) {
		return nullptr;
	}

	std::unique_lock<std::mutex> lock = playback->lock_producers();
	if (playback->get_free_event_slots() < 1) {
		playback->count_refused(1);
		UtilityFunctions::push_warning("AudioSynthPlayer: note event queue is full, note dropped.");
		return nullptr;
	}

	Ref<SynthNoteContext> context = prepare_note();

	SynthNoteEvent event;
	event.type = SynthNoteEvent::START_NOTE;
	event.pool = voice_pool;
	event.context = context;
	playback->push_events_locked(&event, 1);

	return context;
}

int64_t AudioSynthPlayer::get_mixed_frames() const {
	return playback.is_valid() ? playback->get_mixed_frames() : 0;
}

float AudioSynthPlayer::get_dsp_load() const {
	return playback.is_valid() && is_playing() && !get_stream_paused() ? playback->get_dsp_load() : 0.0f;
}

float AudioSynthPlayer::get_dsp_load_peak() const {
	return playback.is_valid() && is_playing() && !get_stream_paused() ? playback->get_dsp_load_peak() : 0.0f;
}

int AudioSynthPlayer::get_active_voice_count() const {
	return playback.is_valid() && is_playing() && !get_stream_paused() ? playback->get_sounding_voice_count() : 0;
}

Dictionary AudioSynthPlayer::get_stats() const {
	Dictionary stats;
	stats["dsp_load"] = get_dsp_load();
	stats["dsp_load_peak"] = get_dsp_load_peak();
	stats["voices"] = get_active_voice_count();
	stats["polyphony"] = polyphony;
	stats["stolen_notes"] = get_stolen_note_count();
	stats["shed_notes"] = get_shed_note_count();
	// 0 also while it is stopped or paused.
	stats["voice_limit"] = playback.is_valid() && is_playing() && !get_stream_paused() ? playback->get_voice_limit() : 0;
	stats["late_events"] = get_late_event_count();
	stats["clipped_samples"] = get_clipped_sample_count();
	stats["non_finite_samples"] = get_non_finite_sample_count();
	stats["ramp_overflows"] = get_ramp_overflow_count();
	stats["pending_events"] = playback.is_valid() ? playback->get_pending_event_count() : 0;
	return stats;
}

int64_t AudioSynthPlayer::get_late_event_count() const {
	return playback.is_valid() ? playback->get_late_event_count() : 0;
}

int64_t AudioSynthPlayer::get_stolen_note_count() const {
	return playback.is_valid() ? playback->get_stolen_note_count() : 0;
}

int64_t AudioSynthPlayer::get_shed_note_count() const {
	return playback.is_valid() ? playback->get_shed_note_count() : 0;
}

void AudioSynthPlayer::set_load_shedding(bool p_enabled) {
	load_shedding = p_enabled;
	if (playback.is_valid()) {
		playback->set_load_shedding(p_enabled);
	}
}

int64_t AudioSynthPlayer::get_clipped_sample_count() const {
	return playback.is_valid() ? playback->get_clipped_sample_count() : 0;
}

int64_t AudioSynthPlayer::get_non_finite_sample_count() const {
	return playback.is_valid() ? playback->get_non_finite_sample_count() : 0;
}

bool AudioSynthPlayer::is_master_chain_bypassed() const {
	return playback.is_valid() && playback->is_master_chain_bypassed();
}

int64_t AudioSynthPlayer::get_ramp_overflow_count() const {
	return playback.is_valid() ? playback->get_ramp_overflow_count() : 0;
}

int AudioSynthPlayer::get_free_event_slots() const {
	return playback.is_valid() ? playback->get_free_event_slots() : SynthAudioStreamPlayback::EVENT_QUEUE_SIZE - SynthAudioStreamPlayback::RELEASE_RESERVE;
}

float AudioSynthPlayer::tuned_note(float p_note) const {
	if (configuration.is_null() || !configuration->uses_tuning()) {
		return p_note;
	}
	return tuning_slot->apply(p_note);
}

Ref<SynthNoteContext> AudioSynthPlayer::schedule_note(float p_note, float p_velocity, int64_t p_on_frame, int64_t p_off_frame, const Dictionary &p_controls) {
	ERR_FAIL_COND_V_MSG(p_on_frame < 0, Ref<SynthNoteContext>(), "AudioSynthPlayer: on_frame must be >= 0.");
	ERR_FAIL_COND_V_MSG(p_off_frame >= 0 && p_off_frame < p_on_frame, Ref<SynthNoteContext>(), "AudioSynthPlayer: off_frame must be >= on_frame, or -1 for no note-off.");
	if (OutputStage::reject_non_finite(p_note, "note") || OutputStage::reject_non_finite(p_velocity, "velocity")) {
		return Ref<SynthNoteContext>();
	}

	if (!configuration.is_valid() || !ensure_playback()) {
		UtilityFunctions::push_warning("AudioSynthPlayer: cannot schedule a note without a configuration and a playback.");
		return nullptr;
	}

	std::vector<std::pair<String, float>> controls;
	Array keys = p_controls.keys();
	for (int i = 0; i < keys.size(); i++) {
		Variant key = keys[i];
		Variant value = p_controls[key];
		if (key.get_type() != Variant::STRING && key.get_type() != Variant::STRING_NAME) {
			UtilityFunctions::push_warning("AudioSynthPlayer: control names must be strings, control skipped.");
			continue;
		}
		if (value.get_type() != Variant::INT && value.get_type() != Variant::FLOAT) {
			UtilityFunctions::push_warning("AudioSynthPlayer: control values must be numbers, control skipped.");
			continue;
		}
		const String name = key;
		// Before the events are counted: a refused control takes no slot.
		if (OutputStage::reject_non_finite((float)value, name)) {
			continue;
		}
		controls.emplace_back(name, value);
	}

	if (!ensure_voice_pool()) {
		UtilityFunctions::push_warning("AudioSynthPlayer: cannot create a voice engine, note dropped.");
		return nullptr;
	}

	// Before the producer lock is taken: resolving a master parameter takes it.
	std::vector<std::shared_ptr<SynthParameterSet>> master_targets;
	std::vector<int> macro_slots; // -1: not a macro; -2: one the sound does not have
	for (const std::pair<String, float> &control : controls) {
		String effect_name;
		const bool master = AudioStreamGeneratorEngine::parse_master_name(control.first, effect_name);
		master_targets.push_back(master ? playback->master_parameter_set(effect_name, p_on_frame) : nullptr);
		String macro_name;
		int slot = -1;
		if (synth_parse_macro_name(control.first, macro_name)) {
			slot = find_macro(macro_name, "schedule_note");
			slot = slot < 0 ? -2 : slot;
		}
		macro_slots.push_back(slot);
	}

	// The whole note or nothing: a note whose note-off did not fit would never end.
	const int needed = (p_off_frame >= 0 ? 3 : 2) + (int)controls.size();
	std::unique_lock<std::mutex> lock = playback->lock_producers();
	if (playback->get_free_event_slots() < needed) {
		playback->count_refused(needed);
		UtilityFunctions::push_warning("AudioSynthPlayer: note event queue is full, note dropped.");
		return nullptr;
	}

	Ref<SynthNoteContext> context = prepare_note();

	std::vector<SynthNoteEvent> events;
	events.reserve(needed);
	SynthNoteEvent event;
	event.type = SynthNoteEvent::START_NOTE;
	event.pool = voice_pool;
	event.context = context;
	event.frame = p_on_frame;
	events.push_back(event);

	// Per-note controls go to the parameters of the voice that gets the note, on the note-on frame.
	// A "master." control is not a voice's: it sets the master chain on the note's frame.
	for (size_t i = 0; i < controls.size(); i++) {
		const std::pair<String, float> &control = controls[i];
		// A macro is shared by all voices: as "master.", it is set on the note's frame.
		if (macro_slots[i] != -1) {
			if (macro_slots[i] >= 0) {
				SynthNoteEvent macro_event;
				macro_event.type = SynthNoteEvent::SET_MACRO;
				macro_event.macro = (uint8_t)macro_slots[i];
				macro_event.value = control.second;
				macro_event.frame = p_on_frame;
				events.push_back(macro_event);
			}
			continue;
		}
		if (master_targets[i]) {
			SynthNoteEvent master_event;
			master_event.type = SynthNoteEvent::SET_PARAMETER;
			master_event.targets = master_targets[i];
			master_event.value = control.second;
			master_event.frame = p_on_frame;
			events.push_back(master_event);
			continue;
		}
		const int slot = voice_pool->resolve_control(control.first);
		if (slot < 0) {
			UtilityFunctions::push_warning("AudioSynthPlayer: unknown control '" + control.first + "': " + voice_pool->describe_unknown(control.first));
			continue;
		}
		SynthNoteEvent param_event;
		param_event.type = SynthNoteEvent::SET_NOTE_PARAMETER;
		param_event.pool = voice_pool;
		param_event.context = context;
		param_event.slot = slot;
		param_event.value = control.second;
		param_event.frame = p_on_frame;
		events.push_back(param_event);
	}

	SynthNoteEvent on_event;
	on_event.type = SynthNoteEvent::NOTE_ON;
	on_event.context = context;
	on_event.note = tuned_note(p_note);
	on_event.velocity = p_velocity;
	on_event.note_start = 1;
	context->set_starts_asked(1);
	on_event.frame = p_on_frame;
	events.push_back(on_event);

	if (p_off_frame >= 0) {
		SynthNoteEvent off_event;
		off_event.type = SynthNoteEvent::NOTE_OFF;
		off_event.context = context;
		off_event.frame = p_off_frame;
		events.push_back(off_event);
	}

	playback->push_events_locked(events.data(), (int)events.size());
	return context;
}

std::shared_ptr<SynthParameterSet> AudioSynthPlayer::resolve_targets(const String &p_name, int64_t p_frame) {
	String effect_name;
	if (AudioStreamGeneratorEngine::parse_master_name(p_name, effect_name)) {
		return playback.is_valid() ? playback->master_parameter_set(effect_name, p_frame) : nullptr;
	}
	return voice_pool.is_valid() ? voice_pool->parameter_set(p_name) : nullptr;
}

void AudioSynthPlayer::queue_parameter(int p_type, const String &p_name, float p_value, int64_t p_frame, int64_t p_ramp_frames, const char *p_what) {
	if (OutputStage::reject_non_finite(p_value, p_name)) {
		return;
	}
	String macro_name;
	const bool is_macro = synth_parse_macro_name(p_name, macro_name);
	const int macro_slot = is_macro ? find_macro(macro_name, p_what) : -1;
	if (is_macro && macro_slot < 0) {
		return;
	}
	if (!ensure_playback()) {
		UtilityFunctions::push_warning("AudioSynthPlayer: cannot schedule a parameter without a playback.");
		return;
	}

	// Engines in the pool own duplicates of the parameter. The audio thread may
	// be reading them, so the change is queued at p_frame; the configuration's
	// base value is left alone (unlike set_parameter()).
	SynthNoteEvent event;
	event.type = (SynthNoteEvent::Type)p_type;
	if (is_macro) {
		event.type = SynthNoteEvent::SET_MACRO;
		event.macro = (uint8_t)macro_slot;
	} else {
		event.targets = resolve_targets(p_name, p_frame);
		if (!event.targets) {
			const String why = voice_pool.is_valid() && !p_name.begins_with("master.") ? ": " + voice_pool->describe_unknown(p_name) : String();
			UtilityFunctions::push_warning(String("AudioSynthPlayer: ") + p_what + ": unknown parameter '" + p_name + "'" + why);
			return;
		}
	}
	event.value = p_value;
	event.frame = p_frame;
	event.ramp_frames = (int32_t)CLAMP(p_ramp_frames, (int64_t)0, (int64_t)INT32_MAX);
	if (!playback->push_event(event)) {
		UtilityFunctions::push_warning(String("AudioSynthPlayer: note event queue is full, ") + p_what + " dropped.");
	}
}

void AudioSynthPlayer::schedule_parameter(const String &p_name, float p_value, int64_t p_frame) {
	queue_parameter(SynthNoteEvent::SET_PARAMETER, p_name, p_value, p_frame, 0, "schedule_parameter");
}

void AudioSynthPlayer::schedule_parameter_ramp(const String &p_name, float p_value, int64_t p_frame, int64_t p_ramp_frames) {
	ERR_FAIL_COND_MSG(p_frame < 0, "AudioSynthPlayer: frame must be >= 0.");
	queue_parameter(SynthNoteEvent::RAMP_PARAMETER, p_name, p_value, p_frame, p_ramp_frames, "schedule_parameter_ramp");
}

void AudioSynthPlayer::schedule_gain_ramp(float p_gain, int64_t p_frame, int p_ramp_frames, int p_stage) {
	ERR_FAIL_COND_MSG(p_frame < 0, "AudioSynthPlayer: frame must be >= 0.");
	ERR_FAIL_INDEX_MSG(p_stage, SynthAudioStreamPlayback::GAIN_STAGES, "AudioSynthPlayer: invalid gain stage.");
	if (OutputStage::reject_non_finite(p_gain, "gain")) {
		return;
	}
	if (!ensure_playback()) {
		UtilityFunctions::push_warning("AudioSynthPlayer: no playback, gain ramp dropped.");
		return;
	}
	if (!playback->queue_gain_ramp(p_gain, p_frame, p_ramp_frames, p_stage)) {
		UtilityFunctions::push_warning("AudioSynthPlayer: note event queue is full, gain ramp dropped.");
	}
}

void AudioSynthPlayer::schedule_pitch_scale_ramp(float p_scale, int64_t p_frame, int p_ramp_frames) {
	ERR_FAIL_COND_MSG(p_frame < 0, "AudioSynthPlayer: frame must be >= 0.");
	if (OutputStage::reject_non_finite(p_scale, "scale")) {
		return;
	}
	if (!ensure_playback()) {
		UtilityFunctions::push_warning("AudioSynthPlayer: no playback, pitch scale ramp dropped.");
		return;
	}
	if (!playback->queue_pitch_scale_ramp(p_scale, p_frame, p_ramp_frames)) {
		UtilityFunctions::push_warning("AudioSynthPlayer: note event queue is full, pitch scale ramp dropped.");
	}
}

Ref<ModulatedParameter> AudioSynthPlayer::resolve_configuration_parameter(const String &p_name) const {
	return configuration->resolve_sound_parameter(p_name);
}

SynthTarget AudioSynthPlayer::resolve_master_target(const String &p_effect_name) const {
	if (p_effect_name.ends_with(".note")) {
		return SynthTarget();
	}
	const SynthTarget target = AudioStreamGeneratorEngine::resolve_target_in(
			[this](const String &p_param) { return resolve_master_parameter(p_param); }, p_effect_name);
	return target.next_note_only ? SynthTarget() : target;
}

// The configuration's own parameters and sources, which no thread plays.
void AudioSynthPlayer::write_configuration(const SynthTarget &p_target, float p_value) {
	if (p_target.parameter.is_valid() && p_target.value == p_target.parameter->base_slot()) {
		p_target.parameter->set_base_value(p_value);
		return;
	}
	p_target.value->set(p_target.clamp(p_value));
	if (p_target.mark != nullptr) {
		p_target.mark->set(1.0f);
	}
}

Ref<ModulatedParameter> AudioSynthPlayer::resolve_master_parameter(const String &p_effect_name) const {
	const Ref<EffectChain> chain = master_effects_in_use();
	int index = 0;
	String param_name;
	if (chain.is_null() || !AudioStreamGeneratorEngine::parse_effect_name(p_effect_name, index, param_name)) {
		return Ref<ModulatedParameter>();
	}
	// Numbered as in the copy that plays, which leaves empty entries out.
	const TypedArray<SynthAudioEffect> effects = chain->get_effects();
	for (int i = 0; i < effects.size(); i++) {
		const Ref<SynthAudioEffect> effect = effects[i];
		if (effect.is_valid() && index-- == 0) {
			return effect->get_parameter(param_name);
		}
	}
	return Ref<ModulatedParameter>();
}

bool AudioSynthPlayer::has_parameter(const String &p_name) const {
	if (configuration.is_null()) {
		return false;
	}

	String macro_name;
	if (synth_parse_macro_name(p_name, macro_name)) {
		return has_macro(macro_name);
	}

	String effect_name;
	if (AudioStreamGeneratorEngine::parse_master_name(p_name, effect_name)) {
		if (has_live_playback()) {
			return playback->master_parameter_set(effect_name) != nullptr;
		}
		// No chain is playing yet: ask the configuration's.
		return resolve_master_target(effect_name).is_valid();
	}

	// A pooled voice engine is what schedule_note and schedule_parameter resolve
	// against, so prefer one; before any voice exists, ask a temporary engine.
	for (int i = 0; voice_pool.is_valid() && i < voice_pool->get_voice_count(); i++) {
		const Ref<SynthVoice> &voice = voice_pool->get_voice(i);
		if (voice->get_engine().is_valid()) {
			return voice->resolve_target(p_name).is_valid();
		}
	}

	Ref<AudioStreamGeneratorEngine> engine = EngineFactory::create_engine_from_config(configuration);
	if (engine.is_null()) {
		return false;
	}
	return p_name == SynthPan::NAME || (p_name == SynthVoice::GLIDE_NAME && engine->can_glide()) || engine->resolve_target(p_name).is_valid();
}

void AudioSynthPlayer::restart_stream() {
	if (stream.is_null()) {
		return;
	}
	if (is_playing() || get_stream_paused()) {
		stop();
	}
	release_playback();
	renew_level_tap(); // The pool stays, so its values do
	play();
	playback.unref();
	acquire_playback(); // also re-sends the master chain
}

bool AudioSynthPlayer::queue_context_event(const Ref<SynthNoteContext> &p_context, int p_type, float p_note, float p_velocity) {
	ERR_FAIL_COND_V_MSG(p_context.is_null(), false, "AudioSynthPlayer: context is null.");
	if (!ensure_playback()) {
		return false;
	}
	hand_over_host_pitch();

	SynthNoteEvent event;
	event.type = (SynthNoteEvent::Type)p_type;
	event.context = p_context;
	event.note = p_note;
	event.velocity = p_velocity;
	if (event.type == SynthNoteEvent::NOTE_ON) {
		event.note_start = p_context->get_starts_asked() + 1;
	}

	if (!playback->push_event(event)) {
		UtilityFunctions::push_warning("AudioSynthPlayer: note event queue is full, event dropped.");
		return false;
	}
	if (event.type == SynthNoteEvent::NOTE_ON) {
		p_context->set_starts_asked(event.note_start); // What is sent from now on is for this note
	}
	return true;
}

void AudioSynthPlayer::play_note_on_context(const Ref<SynthNoteContext> &p_context, float p_note, float p_velocity) {
	if (OutputStage::reject_non_finite(p_note, "note") || OutputStage::reject_non_finite(p_velocity, "velocity")) {
		return;
	}
	queue_context_event(p_context, SynthNoteEvent::NOTE_ON, tuned_note(p_note), p_velocity);
}

void AudioSynthPlayer::play_note_off_context(const Ref<SynthNoteContext> &p_context) {
	queue_context_event(p_context, SynthNoteEvent::NOTE_OFF, 0.0f, 0.0f);
}

bool AudioSynthPlayer::queue_note_expression(const Ref<SynthNoteContext> &p_context, int p_lane, float p_value, int64_t p_frame, int64_t p_ramp_frames, const char *p_what) {
	if (p_context.is_null() || p_context->get_player_id() != get_instance_id()) {
		UtilityFunctions::push_warning(String("AudioSynthPlayer: ") + p_what + " needs a note of this player.");
		return false;
	}
	if (OutputStage::reject_non_finite(p_value, p_what)) {
		return false;
	}
	// Stopped: its notes are gone, and this must not start it.
	if (playback.is_null() || playback->is_abandoned() || (!is_playing() && !get_stream_paused())) {
		return false;
	}
	SynthNoteEvent event;
	event.type = SynthNoteEvent::NOTE_EXPRESSION;
	event.context = p_context;
	event.lane = (uint8_t)p_lane;
	event.note_start = p_context->get_starts_asked();
	event.value = p_value;
	event.frame = p_frame;
	event.ramp_frames = (int32_t)CLAMP(p_ramp_frames, (int64_t)0, (int64_t)INT32_MAX);
	if (!playback->push_event(event)) {
		UtilityFunctions::push_warning(String("AudioSynthPlayer: note event queue is full, ") + p_what + " dropped.");
		return false;
	}
	if (get_stream_paused()) {
		// Taken in now, or a value sent every frame would fill the queue.
		AudioServer *server = AudioServer::get_singleton();
		server->lock();
		if (!playback->is_abandoned()) {
			playback->apply_due_events();
		}
		server->unlock();
	}
	return true;
}

bool AudioSynthPlayer::schedule_note_expression(const Ref<SynthNoteContext> &p_context, int p_slot, float p_value, int64_t p_frame, int64_t p_ramp_frames) {
	ERR_FAIL_INDEX_V_MSG(p_slot, SynthNoteContext::EXPRESSION_SLOTS, false, "AudioSynthPlayer: expression slots are 0 to 3.");
	return queue_note_expression(p_context, p_slot, p_value, p_frame, p_ramp_frames, "schedule_note_expression");
}

bool AudioSynthPlayer::schedule_note_bend(const Ref<SynthNoteContext> &p_context, float p_semitones, int64_t p_frame, int64_t p_ramp_frames) {
	return queue_note_expression(p_context, SynthNoteContext::BEND_LANE, p_semitones, p_frame, p_ramp_frames, "schedule_note_bend");
}

void AudioSynthPlayer::stop_all_notes() {
	if (!playback.is_valid()) {
		return;
	}

	// Every voice in the mix releases (applied on the audio thread).
	if (!playback->release_all_voices()) {
		UtilityFunctions::push_warning("AudioSynthPlayer: note event queue is full, stop_all_notes dropped.");
	}
}

bool AudioSynthPlayer::schedule_release_all(int64_t p_frame) {
	// Stopped or never started: nothing sounds, and this must not start it.
	if (!has_stream_playback()) {
		return true;
	}
	follow_play();
	if (!playback.is_valid() || playback->is_abandoned()) {
		acquire_playback();
	}
	return playback.is_null() || playback->release_all_voices(p_frame);
}

bool AudioSynthPlayer::schedule_silence(int64_t p_frame) {
	// Stopped or never started: nothing sounds, and this must not start it.
	if (!has_stream_playback()) {
		return true;
	}
	follow_play();
	if (!playback.is_valid() || playback->is_abandoned()) {
		acquire_playback();
	}
	return playback.is_null() || playback->queue_silence(p_frame);
}

void AudioSynthPlayer::set_parameter(const String &p_name, float p_value) {
	String macro_name;
	if (synth_parse_macro_name(p_name, macro_name)) {
		set_macro(macro_name, p_value);
		return;
	}
	if (!configuration.is_valid() || OutputStage::reject_non_finite(p_value, p_name)) {
		return;
	}

	// The configuration's copy is what engines created from now on start from.
	// "pan" has no place there.
	String effect_name;
	if (AudioStreamGeneratorEngine::parse_master_name(p_name, effect_name)) {
		const SynthTarget target = resolve_master_target(effect_name);
		if (target.is_valid()) {
			write_configuration(target, p_value);
		}
	} else {
		// The unison and oscillator B settings have no parameter until one is set. Only their own
		// names make one: there is no modulation to reach on a new one.
		VASynthConfiguration *va = Object::cast_to<VASynthConfiguration>(configuration.ptr());
		if (va != nullptr) {
			va->require_optional_parameter(p_name);
		}
		const SynthTarget target = AudioStreamGeneratorEngine::resolve_target_in(
				[this](const String &p_param) { return resolve_configuration_parameter(p_param); }, p_name);
		if (target.is_valid()) {
			write_configuration(target, p_value);
		}
	}

	// Engines already in the pool own duplicates of the parameter. The audio
	// thread may be reading them, so the change is queued and applied there.
	const std::shared_ptr<SynthParameterSet> targets = resolve_targets(p_name);
	if (!targets) {
		return;
	}
	SynthNoteEvent event;
	event.type = SynthNoteEvent::SET_PARAMETER;
	event.targets = targets;
	event.value = p_value;
	if (playback.is_valid() && is_playing()) {
		if (!playback->push_event(event)) {
			UtilityFunctions::push_warning("AudioSynthPlayer: note event queue is full, set_parameter dropped.");
		}
		return;
	}

	// Paused, stopped or outside the tree. Under the lock the audio thread is not
	// mixing, so the value is set here and now.
	AudioServer *server = AudioServer::get_singleton();
	server->lock();
	if (playback.is_null() || playback->is_abandoned()) {
		// Nothing left to play it: no queue and no ramp to take account of.
		for (const SynthTarget &target : targets->parameters) {
			if (!target.is_valid()) {
				continue;
			}
			if (!target.note_scoped && target.parameter.is_valid()) {
				target.set_base(p_value);
			} else {
				target.drop_note();
				target.write_shared(p_value);
			}
		}
	} else {
		if (get_stream_paused()) {
			// The playback goes on later. What was asked for earlier must not
			// undo this then, so it is taken in first.
			playback->apply_due_events();
		} else {
			// Stopped: its notes and waiting events are about to be dropped. Godot
			// still mixes it once to fade it out, and that mix would apply an
			// earlier change: queue this one behind it.
			playback->push_events(&event, 1, false);
		}
		playback->set_parameter_now(*targets, p_value);
	}
	server->unlock();
}

bool AudioSynthPlayer::set_macro(const String &p_name, float p_value) {
	if (OutputStage::reject_non_finite(p_value, p_name)) {
		return false;
	}
	// A new name gets a slot with this value: the configuration may come later.
	const float value = CLAMP(p_value, 0.0f, 1.0f);
	const int slot = macro_block->add(p_name, value);
	if (slot < 0) {
		return false;
	}
	// A paused playback goes on later: a change that was due must not undo this one.
	if (playback.is_valid() && !playback->is_abandoned() && get_stream_paused()) {
		AudioServer *server = AudioServer::get_singleton();
		server->lock();
		playback->apply_due_events();
		server->unlock();
	}
	macro_block->set(slot, value);
	if (configuration.is_valid() && !macro_block->get_names().has(p_name)) {
		if (macro_block->warn_once(slot)) {
			UtilityFunctions::push_warning("AudioSynthPlayer: set_macro: the configuration has no macro '" + p_name + "'.");
		}
		return false;
	}
	return true;
}

float AudioSynthPlayer::get_macro(const String &p_name) const {
	const int slot = macro_block->find(p_name);
	return slot >= 0 ? macro_block->get_target(slot) : 0.0f;
}

bool AudioSynthPlayer::has_macro(const String &p_name) const {
	return macro_block->get_names().has(p_name);
}

PackedStringArray AudioSynthPlayer::get_macro_names() const {
	return macro_block->get_names();
}

int AudioSynthPlayer::find_macro(const String &p_name, const char *p_what) {
	if (has_macro(p_name)) {
		return macro_block->find(p_name);
	}
	// Remembered in a slot, so that a call on every frame warns only once.
	const int slot = macro_block->add(p_name, 0.0f);
	if (slot < 0 || macro_block->warn_once(slot)) {
		UtilityFunctions::push_warning(String("AudioSynthPlayer: ") + p_what + ": the configuration has no macro '" + p_name + "'.");
	}
	return -1;
}

bool AudioSynthPlayer::schedule_macro(const String &p_name, float p_value, int64_t p_frame) {
	ERR_FAIL_COND_V_MSG(p_frame < 0, false, "AudioSynthPlayer: frame must be >= 0.");
	if (OutputStage::reject_non_finite(p_value, p_name)) {
		return false;
	}
	const int slot = find_macro(p_name, "schedule_macro");
	if (slot < 0) {
		return false;
	}
	if (!ensure_playback()) {
		UtilityFunctions::push_warning("AudioSynthPlayer: cannot schedule a macro without a playback.");
		return false;
	}
	SynthNoteEvent event;
	event.type = SynthNoteEvent::SET_MACRO;
	event.macro = (uint8_t)slot;
	event.value = p_value;
	event.frame = p_frame;
	if (!playback->push_event(event)) {
		UtilityFunctions::push_warning("AudioSynthPlayer: note event queue is full, schedule_macro dropped.");
		return false;
	}
	return true;
}

} // namespace godot
