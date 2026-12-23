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
// has changed since the last mix, or when it starts past position 0. Without them
// the 3D player cannot start at all, so the host is always started just past 0.
constexpr double HOST_START_SECONDS = 0.001;
constexpr uint64_t HOST_RETRY_MSEC = 100;

bool is_positional_player(const Node *p_node) {
	return Object::cast_to<AudioStreamPlayer2D>(p_node) != nullptr || Object::cast_to<AudioStreamPlayer3D>(p_node) != nullptr;
}

Ref<SynthSpeakerStream> speaker_of(Node *p_host) {
	const Ref<AudioStream> current = p_host->call("get_stream");
	return Ref<SynthSpeakerStream>(Object::cast_to<SynthSpeakerStream>(current.ptr()));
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
	update_host();
	update_configuration_warnings();
}

void AudioSynthPlayer::set_host(Node *p_host) {
	host_path = NodePath();
	host_object = p_host != nullptr ? (uint64_t)p_host->get_instance_id() : 0;
	host_warned = false;
	update_host();
	update_configuration_warnings();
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
		// A new playback starts at the host's pitch, not with a glide up to it.
		Node *host = Object::cast_to<Node>(ObjectDB::get_instance(attached_host));
		if (host != nullptr) {
			playback->set_host_rate(host->call("get_pitch_scale"));
		}
		speaker_playback = playback->get_instance_id();
	}
}

void AudioSynthPlayer::update_host() {
	// In the editor a stream put on the host would be saved with the scene.
	if (Engine::get_singleton()->is_editor_hint() || !is_inside_tree() || !is_node_ready()) {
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
		speaker.unref();
		return;
	}
	// The host plays while the synth does: again after a stop() on the host.
	if (is_playing() && !(bool)host->call("is_playing") && !(bool)host->call("get_stream_paused")) {
		const uint64_t now = Time::get_singleton()->get_ticks_msec();
		if (now - host_played_at_msec >= HOST_RETRY_MSEC) {
			host_played_at_msec = now;
			host->call("play", HOST_START_SECONDS);
		}
	}
	// The node must be mixed before the host, that is, have started after it.
	const uint64_t mixed = speaker->mixed.load();
	if (mixed != ordered_play && mixed == speaker->latest.load() && playback.is_valid() && !playback->is_abandoned() && is_playing() && !get_stream_paused()) {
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
	const bool fresh = shared.is_null();
	if (fresh) {
		shared.instantiate();
		shared->previous = p_host->call("get_stream");
	}
	sync_host();
	AudioServer *server = AudioServer::get_singleton();
	server->lock();
	speaker_playback = playback.is_valid() ? (uint64_t)playback->get_instance_id() : 0;
	const bool attached = shared->attach(get_instance_id(), playback);
	server->unlock();
	attached_host = p_host->get_instance_id();
	ordered_play = 0;
	if (!attached) {
		UtilityFunctions::push_warning("AudioSynthPlayer: the host already plays " + String::num_int64(SynthSpeakerStream::MAX_SOURCES) + " synths, so this one is silent.");
		return;
	}
	speaker = shared;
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
	if (unused && host != nullptr && speaker_of(host) == speaker) {
		host->call("set_stream", speaker->previous);
	}
	speaker.unref();
}

} // namespace godot
