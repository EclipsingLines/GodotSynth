#include "synth_speaker.h"
#include <algorithm>
#include <mutex>
#include <vector>

namespace godot {

namespace {
// Every speaker and driver playback that exists (see keep_remaining_alive()).
std::mutex live_mutex;
std::vector<RefCounted *> live;

void add_live(RefCounted *p_object) {
	std::lock_guard<std::mutex> lock(live_mutex);
	live.push_back(p_object);
}

void remove_live(RefCounted *p_object) {
	std::lock_guard<std::mutex> lock(live_mutex);
	live.erase(std::remove(live.begin(), live.end(), p_object), live.end());
}

void silence(AudioFrame *p_buffer, int p_frames) {
	for (int i = 0; i < p_frames; i++) {
		p_buffer[i] = AudioFrame();
	}
}
} // namespace

bool SynthSpeakerStream::attach(uint64_t p_owner, const Ref<SynthAudioStreamPlayback> &p_playback) {
	for (Source &source : sources) {
		if (source.playback.is_null() || source.leaving) {
			source.playback = p_playback;
			source.owner = p_owner;
			source.generation++;
			source.leaving = false;
			return true;
		}
	}
	return false;
}

void SynthSpeakerStream::detach(uint64_t p_owner) {
	for (Source &source : sources) {
		if (source.owner == p_owner) {
			source.leaving = true;
			source.owner = 0;
		}
	}
}

void SynthSpeakerStream::rebind(uint64_t p_owner, const Ref<SynthAudioStreamPlayback> &p_playback) {
	for (Source &source : sources) {
		if (source.owner == p_owner && source.playback != p_playback) {
			source.playback = p_playback;
			source.generation++;
		}
	}
}

bool SynthSpeakerStream::is_unused() const {
	for (const Source &source : sources) {
		if (source.playback.is_valid() && !source.leaving) {
			return false;
		}
	}
	return true;
}

Ref<AudioStreamPlayback> SynthSpeakerStream::_instantiate_playback() const {
	Ref<SynthSpeakerPlayback> playback;
	playback.instantiate();
	playback->stream = Ref<SynthSpeakerStream>(const_cast<SynthSpeakerStream *>(this));
	playback->number = latest.fetch_add(1) + 1;
	return playback;
}

SynthSpeakerPlayback::SynthSpeakerPlayback() {
	add_live(this);
}

SynthSpeakerPlayback::~SynthSpeakerPlayback() {
	remove_live(this);
}

// Audio thread. The host's player pans and attenuates what comes out of here.
int SynthSpeakerPlayback::_mix(AudioFrame *p_buffer, float p_rate_scale, int p_frames) {
	silence(p_buffer, p_frames);
	if (stream.is_null() || number != stream->latest.load()) {
		return p_frames;
	}
	stream->mixed.store(number);

	for (int s = 0; s < SynthSpeakerStream::MAX_SOURCES; s++) {
		const SynthSpeakerStream::Source &source = stream->sources[s];
		if (source.playback.is_null()) {
			continue;
		}
		State &state = states[s];
		if (state.generation != source.generation) {
			state = State();
			state.generation = source.generation;
		}
		SynthAudioStreamPlayback *playback = source.playback.ptr();
		if (!source.leaving) {
			playback->set_host_rate(p_rate_scale);
		}
		const uint64_t block = playback->get_block_serial();
		if (block == state.block) {
			continue; // Nothing new: paused, stopped or not started
		}
		state.block = block;
		const float target = source.leaving ? 0.0f : playback->get_follower_gain();
		const float *mono = playback->get_block();
		const int frames = MIN(p_frames, playback->get_block_frames());
		const float step = frames > 0 ? (target - state.gain) / (float)frames : 0.0f;
		for (int i = 0; i < frames; i++) {
			const float value = mono[i] * (state.gain + step * (float)(i + 1));
			p_buffer[i].left += value;
			p_buffer[i].right += value;
		}
		state.gain = target;
	}
	return p_frames;
}

SynthDriverPlayback::SynthDriverPlayback() {
	add_live(this);
}

SynthDriverPlayback::~SynthDriverPlayback() {
	remove_live(this);
}

void SynthDriverPlayback::_start(double p_from_pos) {
	active = true;
	if (source.is_valid() && source->get_mixed_frames() == 0) {
		source->_start(p_from_pos);
	}
}

double SynthDriverPlayback::_get_playback_position() const {
	return source.is_valid() ? source->get_current_time() : 0.0;
}

int SynthDriverPlayback::_mix(AudioFrame *p_buffer, float p_rate_scale, int p_frames) {
	if (source.is_null() || !source->render_as_driver(number, p_buffer, p_rate_scale, p_frames)) {
		silence(p_buffer, p_frames);
	}
	return p_frames;
}

void SynthDriverPlayback::keep_remaining_alive() {
	std::lock_guard<std::mutex> lock(live_mutex);
	for (RefCounted *object : live) {
		// Two references, as for SynthAudioStreamPlayback.
		object->reference();
		object->reference();
	}
	live.clear();
}

} // namespace godot
