#include "synth_speaker.h"
#include "rt_check.h"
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
	// An empty place first: a leaving one may still be fading out.
	Source *place = nullptr;
	for (Source &source : sources) {
		if (source.playback.is_null()) {
			place = &source;
			break;
		}
		if (source.leaving && place == nullptr) {
			place = &source;
		}
	}
	if (place == nullptr) {
		return false;
	}
	place->playback = p_playback;
	place->owner = p_owner;
	place->generation++;
	place->leaving = false;
	place->faded = false;
	return true;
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

bool SynthSpeakerStream::is_full() const {
	for (const Source &source : sources) {
		if (source.playback.is_null() || source.leaving) {
			return false;
		}
	}
	return true;
}

bool SynthSpeakerStream::has_faded() const {
	for (const Source &source : sources) {
		if (source.playback.is_valid() && source.faded) {
			return true;
		}
	}
	return false;
}

void SynthSpeakerStream::release_faded(Ref<SynthAudioStreamPlayback> (&r_released)[MAX_SOURCES]) {
	for (int i = 0; i < MAX_SOURCES; i++) {
		if (sources[i].leaving && sources[i].faded) {
			r_released[i] = sources[i].playback;
			sources[i].playback.unref();
			sources[i].faded = false;
		}
	}
}

void SynthSpeakerStream::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_previous", "stream"), &SynthSpeakerStream::set_previous);
	ClassDB::bind_method(D_METHOD("get_previous"), &SynthSpeakerStream::get_previous);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "previous", PROPERTY_HINT_RESOURCE_TYPE, "AudioStream", PROPERTY_USAGE_NO_EDITOR), "set_previous", "get_previous");
	ClassDB::bind_method(D_METHOD("set_previous_playback_type", "type"), &SynthSpeakerStream::set_previous_playback_type);
	ClassDB::bind_method(D_METHOD("get_previous_playback_type"), &SynthSpeakerStream::get_previous_playback_type);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "previous_playback_type", PROPERTY_HINT_NONE, "", PROPERTY_USAGE_NO_EDITOR), "set_previous_playback_type", "get_previous_playback_type");
}

Ref<AudioStreamPlayback> SynthSpeakerStream::_instantiate_playback() const {
	Ref<SynthSpeakerPlayback> playback;
	playback.instantiate();
	playback->stream = Ref<SynthSpeakerStream>(const_cast<SynthSpeakerStream *>(this));
	playback->number = made.fetch_add(1) + 1;
	return playback;
}

SynthSpeakerPlayback::SynthSpeakerPlayback() {
	add_live(this);
}

SynthSpeakerPlayback::~SynthSpeakerPlayback() {
	remove_live(this);
}

// Audio thread. The host's player pans and attenuates what comes out of here.
//
// Nothing here may step: what was heard last (State::last) falls to silence over
// a block whenever the blocks stop or change, and new ones fade in from silence.
int SynthSpeakerPlayback::_mix(AudioFrame *p_buffer, float p_rate_scale, int p_frames) {
	const ScopedRealtime realtime;
	silence(p_buffer, p_frames);
	if (stream.is_null() || retired.load()) {
		return p_frames;
	}
	// After play() on the host, the playback before goes on until the new one is
	// mixed, and then fades out while that one fades in.
	const bool replaced = number < stream->mixed.load();
	if (replaced) {
		retired.store(true);
	} else {
		stream->mixed.store(number);
	}

	for (int s = 0; s < SynthSpeakerStream::MAX_SOURCES; s++) {
		SynthSpeakerStream::Source &source = stream->sources[s];
		if (source.playback.is_null()) {
			continue;
		}
		State &state = states[s];
		if (state.generation != source.generation) {
			const float last = state.last;
			state = State();
			state.last = last;
			state.generation = source.generation;
		}
		SynthAudioStreamPlayback *playback = source.playback.ptr();
		if (source.leaving) {
			source.faded = true; // By the end of this call
		} else {
			playback->set_host_rate(p_rate_scale);
		}
		const uint64_t block = playback->get_block_serial();
		// A playback that was given up renders silence, not the rest of its notes,
		// and may be mixed before the new one is bound: its blocks are not copied.
		const bool fresh = block != state.block && !playback->is_abandoned();
		// The synth's node has just started after the host: one block was rendered
		// and not copied. More than that, and this playback was not mixed for a
		// while (the host was paused).
		const bool skipped = block == state.block + 2;
		if (!fresh || block > state.block + 2 || state.gain == 0.0f) {
			for (int i = 0; i < p_frames && state.last != 0.0f; i++) {
				const float value = state.last * (1.0f - (float)(i + 1) / (float)p_frames);
				p_buffer[i].left += value;
				p_buffer[i].right += value;
			}
			state.last = 0.0f;
			state.gain = 0.0f;
		}
		if (!fresh) {
			continue; // Paused, stopped, given up or not started
		}
		state.block = block;
		const float target = source.leaving || replaced ? 0.0f : playback->get_follower_gain();
		const float *mono = playback->get_block(block);
		// A skipped block is crossfaded from, so that the sound does not jump.
		const float *before = skipped && state.gain != 0.0f ? playback->get_block(block - 1) : mono;
		const int frames = MIN(p_frames, playback->get_block_frames());
		const float inverse = frames > 0 ? 1.0f / (float)frames : 0.0f;
		float value = 0.0f;
		for (int i = 0; i < frames; i++) {
			const float x = (float)(i + 1) * inverse;
			value = (before[i] + (mono[i] - before[i]) * x) * (state.gain + (target - state.gain) * x);
			p_buffer[i].left += value;
			p_buffer[i].right += value;
		}
		state.last = value;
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
	const ScopedRealtime realtime;
	if (source.is_null() || !source->render_as_driver(number, p_buffer, p_rate_scale, p_frames)) {
		silence(p_buffer, p_frames);
	}
	return p_frames;
}

bool SynthDriverPlayback::has_remaining() {
	std::lock_guard<std::mutex> lock(live_mutex);
	return !live.empty();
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
