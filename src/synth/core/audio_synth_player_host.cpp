// AudioSynthPlayer's host: the 2D or 3D player it is heard through (see synth_speaker.h).
#include "audio_synth_player.h"
#include "synth_speaker.h"
#include <godot_cpp/classes/audio_server.hpp>
#include <godot_cpp/classes/audio_stream_player2d.hpp>
#include <godot_cpp/classes/audio_stream_player3d.hpp>
#include <godot_cpp/classes/engine.hpp>
#include <godot_cpp/classes/time.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {

namespace {
// A positional player computes its volumes on a physics frame only when something
// has changed since the last mix, or when it starts past position 0. The host is
// started just past 0 as a precaution, so that they are computed for certain.
constexpr double HOST_START_SECONDS = 0.001;
constexpr uint64_t HOST_RETRY_MSEC = 100;

bool is_positional_player(const Node *p_node) {
	return Object::cast_to<AudioStreamPlayer2D>(p_node) != nullptr || Object::cast_to<AudioStreamPlayer3D>(p_node) != nullptr;
}

Ref<SynthSpeakerStream> speaker_of(Node *p_host) {
	const Ref<AudioStream> current = p_host->call("get_stream");
	return Ref<SynthSpeakerStream>(Object::cast_to<SynthSpeakerStream>(current.ptr()));
}

// Not while the host has a synth's stream that is not p_speaker: that one needs
// it to stream. And not over a value someone else has set meanwhile.
void give_playback_type_back(Node *p_host, const Ref<SynthSpeakerStream> &p_speaker) {
	const Ref<SynthSpeakerStream> current = speaker_of(p_host);
	if (current.is_valid() && current != p_speaker) {
		return;
	}
	if (p_speaker->previous_playback_type >= 0 && (int)p_host->call("get_playback_type") == AudioServer::PLAYBACK_TYPE_STREAM) {
		p_host->call("set_playback_type", p_speaker->previous_playback_type);
	}
}

} // namespace

void AudioSynthPlayer::_bind_host_methods() {
	ClassDB::bind_method(D_METHOD("set_host_path", "path"), &AudioSynthPlayer::set_host_path);
	ClassDB::bind_method(D_METHOD("get_host_path"), &AudioSynthPlayer::get_host_path);
	ClassDB::bind_method(D_METHOD("set_host", "host"), &AudioSynthPlayer::set_host);
	ClassDB::bind_method(D_METHOD("get_host"), &AudioSynthPlayer::get_host);
	ADD_PROPERTY(PropertyInfo(Variant::NODE_PATH, "host_path", PROPERTY_HINT_NODE_PATH_VALID_TYPES, "AudioStreamPlayer2D,AudioStreamPlayer3D"),
			"set_host_path", "get_host_path");
}

void AudioSynthPlayer::set_host_path(const NodePath &p_path) {
	host_path = p_path;
	host_object = 0;
	host_warned = false;
	retake_host();
	update_host();
	update_configuration_warnings();
}

void AudioSynthPlayer::set_host(Node *p_host) {
	host_path = NodePath();
	host_object = p_host != nullptr ? (uint64_t)p_host->get_instance_id() : 0;
	host_warned = false;
	retake_host();
	update_host();
	update_configuration_warnings();
}

// The host was set again: one that was given another stream is taken back.
void AudioSynthPlayer::retake_host() {
	if (speaker.is_null()) {
		attached_host = 0;
	}
}

// The node the setting names, of any type; null while there is none.
Node *AudioSynthPlayer::find_host() const {
	if (host_object != 0) {
		return Object::cast_to<Node>(ObjectDB::get_instance(host_object));
	}
	if (host_path.is_empty() || (!is_inside_tree() && host_path.is_absolute())) {
		return nullptr;
	}
	return get_node_or_null(host_path);
}

String AudioSynthPlayer::host_problem() const {
	if (!has_host_setting()) {
		return String();
	}
	const Node *host = find_host();
	if (host == nullptr) {
		return "The host node is missing, so the synth is silent. Point host_path at an AudioStreamPlayer2D or AudioStreamPlayer3D, or clear it.";
	}
	if (!is_positional_player(host)) {
		return "The host is not an AudioStreamPlayer2D or AudioStreamPlayer3D, so the synth is silent.";
	}
	return String();
}

PackedStringArray AudioSynthPlayer::_get_configuration_warnings() const {
	PackedStringArray warnings;
	const String problem = host_problem();
	if (!problem.is_empty()) {
		warnings.push_back(problem);
		return warnings;
	}
	Node *host = find_host();
	if (host != nullptr && speaker_of(host).is_null() && Ref<AudioStream>(host->call("get_stream")).is_valid()) {
		warnings.push_back("The host has a stream of its own. The synth replaces it while it is attached and gives it back afterwards.");
	}
	return warnings;
}

void AudioSynthPlayer::_notification(int p_what) {
	switch (p_what) {
		case NOTIFICATION_EXIT_TREE:
		case NOTIFICATION_PREDELETE:
			detach_host();
			break;
		case NOTIFICATION_ENTER_TREE:
			// The first time, _ready() attaches once the stream plays.
			if (is_node_ready()) {
				update_host();
			}
			break;
	}
}

void AudioSynthPlayer::sync_host() {
	const bool hosted = has_host_setting() && !Engine::get_singleton()->is_editor_hint();
	if (stream.is_valid()) {
		stream->set_drive(hosted);
	}
	if (playback.is_null()) {
		return;
	}
	playback->set_host_state(hosted, hosted ? (float)UtilityFunctions::db_to_linear(get_volume_db()) : 1.0f);
	// The lock only for a new playback: it waits for the mix in progress.
	if (speaker.is_valid() && speaker_playback != (uint64_t)playback->get_instance_id()) {
		AudioServer *server = AudioServer::get_singleton();
		server->lock();
		speaker->rebind(get_instance_id(), playback);
		server->unlock();
		speaker_playback = playback->get_instance_id();
		// A new playback starts at the host's pitch, not with a glide up to it.
		host_pitch_seen = 1.0f;
		host_rate_seen = 1.0f;
		playback->set_host_rate(1.0f);
	}
}

void AudioSynthPlayer::hand_over_host_pitch() {
	if (speaker.is_null() || playback.is_null()) {
		return;
	}
	Node *host = Object::cast_to<Node>(ObjectDB::get_instance(attached_host));
	if (host == nullptr) {
		return;
	}
	const float pitch = host->call("get_pitch_scale");
	if (pitch == host_pitch_seen) {
		host_rate_seen = playback->get_host_rate(); // With Doppler, not pitch_scale alone
		return;
	}
	const float ratio = pitch / host_pitch_seen;
	AudioServer *server = AudioServer::get_singleton();
	server->lock();
	const float rate = playback->get_host_rate();
	// Unless a mix has reported the new pitch_scale already: what the rate has
	// moved by besides that is Doppler, which stays.
	if (Math::abs(rate - host_rate_seen * ratio) >= Math::abs(rate - host_rate_seen)) {
		playback->set_host_rate(rate * ratio);
	}
	host_rate_seen = playback->get_host_rate();
	server->unlock();
	host_pitch_seen = pitch;
}

void AudioSynthPlayer::update_host() {
	if (!is_inside_tree() || !is_node_ready()) {
		return;
	}
	// In the editor a stream put on the host would be saved with the scene. Only
	// the warnings follow the host there: renamed, removed or given a stream.
	if (Engine::get_singleton()->is_editor_hint()) {
		const String warnings = String("\n").join(_get_configuration_warnings());
		if (warnings != editor_warnings) {
			editor_warnings = warnings;
			update_configuration_warnings();
		}
		return;
	}
	Node *host = find_host();
	if (host != nullptr && !is_positional_player(host)) {
		host = nullptr;
	}
	const uint64_t host_id = host != nullptr ? (uint64_t)host->get_instance_id() : 0;
	if (attached_host != 0 && attached_host != host_id) {
		detach_host();
	}
	if (host == nullptr) {
		const String problem = host_problem();
		if (!problem.is_empty() && !host_warned) {
			host_warned = true;
			UtilityFunctions::push_warning("AudioSynthPlayer: " + problem);
		}
	} else if (attached_host == 0 && host->is_inside_tree()) {
		attach_host(host);
	}
	sync_host();
	if (speaker.is_null() || host == nullptr || !host->is_inside_tree()) {
		return;
	}

	if (speaker_of(host) != speaker) {
		// Someone else gave the host a stream. It is theirs now.
		UtilityFunctions::push_warning("AudioSynthPlayer: the host was given another stream, so the synth is silent. Set the host again to take it back.");
		AudioServer *server = AudioServer::get_singleton();
		server->lock();
		speaker->detach(get_instance_id());
		server->unlock();
		give_playback_type_back(host, speaker);
		speaker.unref();
		return;
	}
	hand_over_host_pitch();
	if (speaker->has_faded()) {
		Ref<SynthAudioStreamPlayback> released[SynthSpeakerStream::MAX_SOURCES]; // Freed after the unlock
		AudioServer *server = AudioServer::get_singleton();
		server->lock();
		speaker->release_faded(released);
		server->unlock();
	}
	// The host plays while the synth does: again after a stop() on the host, and
	// when its playback has given way to one of another node with this stream (a
	// copy of the host).
	bool silent = !(bool)host->call("is_playing");
	if (!silent && (bool)host->call("has_stream_playback")) {
		const Ref<AudioStreamPlayback> current = host->call("get_stream_playback");
		const SynthSpeakerPlayback *heard = Object::cast_to<SynthSpeakerPlayback>(current.ptr());
		silent = heard != nullptr && heard->is_retired();
	}
	if (is_playing() && silent && !(bool)host->call("get_stream_paused")) {
		const uint64_t now = Time::get_singleton()->get_ticks_msec();
		if (now - host_played_at_msec >= HOST_RETRY_MSEC) {
			host_played_at_msec = now;
			host->call("play", HOST_START_SECONDS);
		}
	}
	// The node must be mixed before the host, that is, have started after it.
	const uint64_t mixed = speaker->mixed.load();
	// Only once that node's output has faded to the host, so that the restart is
	// not heard.
	if (mixed != ordered_play && playback.is_valid() && playback->is_own_silent() && !playback->is_abandoned() && is_playing() && !get_stream_paused()) {
		AudioServer *server = AudioServer::get_singleton();
		server->lock();
		stream->set_drive(true);
		stream->set_reuse(playback);
		stop();
		play();
		stream->set_reuse(Ref<SynthAudioStreamPlayback>());
		server->unlock();
		ordered_play = mixed;
	}
}

void AudioSynthPlayer::attach_host(Node *p_host) {
	Ref<SynthSpeakerStream> shared = speaker_of(p_host);
	Ref<AudioStream> previous = p_host->call("get_stream");
	int previous_type = p_host->call("get_playback_type");
	if (shared.is_valid() && shared->host != (uint64_t)p_host->get_instance_id()) {
		// Made for another node, and copied here by duplicate() or a saved scene.
		previous = shared->previous;
		// Unless it has been set to something else since.
		if (previous_type == AudioServer::PLAYBACK_TYPE_STREAM && shared->previous_playback_type >= 0) {
			previous_type = shared->previous_playback_type;
		}
		shared.unref();
	}
	const bool fresh = shared.is_null();
	if (!fresh && shared->is_full()) {
		// Tried again on every frame, so that a place that becomes free is taken.
		if (!host_warned) {
			host_warned = true;
			UtilityFunctions::push_warning("AudioSynthPlayer: the host already plays " + String::num_int64(SynthSpeakerStream::MAX_SOURCES) + " synths, so this one is silent.");
		}
		sync_host();
		return;
	}
	if (fresh) {
		shared.instantiate();
		shared->host = p_host->get_instance_id();
		shared->previous = previous;
		shared->previous_playback_type = previous_type;
		p_host->call("set_playback_type", AudioServer::PLAYBACK_TYPE_STREAM);
	}
	sync_host();
	AudioServer *server = AudioServer::get_singleton();
	server->lock();
	speaker_playback = playback.is_valid() ? (uint64_t)playback->get_instance_id() : 0;
	shared->attach(get_instance_id(), playback);
	server->unlock();
	attached_host = p_host->get_instance_id();
	ordered_play = 0;
	speaker = shared;
	host_warned = false;
	host_pitch_seen = 1.0f;
	host_rate_seen = 1.0f;
	if (playback.is_valid()) {
		playback->set_host_rate(1.0f);
	}
	if (fresh) {
		p_host->call("set_stream", shared);
		host_played_at_msec = Time::get_singleton()->get_ticks_msec();
		p_host->call("play", HOST_START_SECONDS);
	}
}

void AudioSynthPlayer::detach_host() {
	if (attached_host == 0) {
		return;
	}
	Node *host = Object::cast_to<Node>(ObjectDB::get_instance(attached_host));
	attached_host = 0;
	if (speaker.is_null()) {
		return;
	}
	AudioServer *server = AudioServer::get_singleton();
	server->lock();
	speaker->detach(get_instance_id());
	const bool unused = speaker->is_unused();
	server->unlock();
	// The last synth to leave gives the host its own stream back, not playing.
	if (unused && host != nullptr) {
		if (speaker_of(host) == speaker) {
			host->call("set_stream", speaker->previous);
		}
		give_playback_type_back(host, speaker);
	}
	speaker.unref();
}

} // namespace godot
