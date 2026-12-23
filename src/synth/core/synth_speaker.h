#ifndef SYNTH_SPEAKER_H
#define SYNTH_SPEAKER_H

#include "synth_audio_stream_playback.h"
#include <atomic>
#include <godot_cpp/classes/audio_stream.hpp>
#include <godot_cpp/classes/audio_stream_playback.hpp>

namespace godot {

// How an AudioSynthPlayer is heard through a 2D or 3D player (its host).
//
// The synth's playback keeps the clock, the voices and the events, and stays on
// the synth's own node, where it is silent. The host plays a SynthSpeakerStream,
// which copies the block the synth has just rendered. So the frame clock does
// not depend on the host: a host that starts on the next physics frame (as the
// positional players do), pauses, leaves the tree or is freed only goes silent.
//
// The AudioServer mixes playbacks newest first. The synth's node must render
// before the host copies, so the player restarts its own node once the host's
// playback runs. That restart plays a SynthDriverPlayback around the same synth
// playback: two entries in the AudioServer never advance one clock twice.

// The stream a host plays. One per host, shared by every synth attached to it.
class SynthSpeakerStream : public AudioStream {
	GDCLASS(SynthSpeakerStream, AudioStream);

public:
	static const int MAX_SOURCES = 16;

	struct Source {
		// Changed only with AudioServer::lock() held.
		Ref<SynthAudioStreamPlayback> playback;
		uint64_t owner = 0; // Instance id of the AudioSynthPlayer
		uint32_t generation = 0;
		bool leaving = false; // Fades out over one block, then the slot is free
	};
	Source sources[MAX_SOURCES];
	// The host's stream before this one. Main thread.
	Ref<AudioStream> previous;
	// The playback made last is the one heard; mixed is its number once it runs.
	mutable std::atomic<uint64_t> latest{ 0 };
	std::atomic<uint64_t> mixed{ 0 };

	// Main thread, with AudioServer::lock() held. False when every slot is taken.
	bool attach(uint64_t p_owner, const Ref<SynthAudioStreamPlayback> &p_playback);
	void detach(uint64_t p_owner);
	void rebind(uint64_t p_owner, const Ref<SynthAudioStreamPlayback> &p_playback);
	bool is_unused() const;

	virtual Ref<AudioStreamPlayback> _instantiate_playback() const override;
	virtual String _get_stream_name() const override { return "SynthSpeakerStream"; }
	virtual double _get_length() const override { return 0.0; }
	virtual bool _is_monophonic() const override { return false; }

protected:
	static void _bind_methods() {}
};

class SynthSpeakerPlayback : public AudioStreamPlayback {
	GDCLASS(SynthSpeakerPlayback, AudioStreamPlayback);

	struct State {
		uint32_t generation = 0;
		uint64_t block = 0; // The last block copied
		float gain = 0.0f;
	};
	State states[SynthSpeakerStream::MAX_SOURCES];
	bool active = false;

protected:
	static void _bind_methods() {}

public:
	Ref<SynthSpeakerStream> stream;
	uint64_t number = 0;

	SynthSpeakerPlayback();
	~SynthSpeakerPlayback();

	virtual void _start(double p_from_pos) override { active = true; }
	virtual void _stop() override { active = false; }
	virtual bool _is_playing() const override { return active; }
	virtual double _get_playback_position() const override { return 0.0; }
	virtual void _seek(double p_time) override {}
	virtual int _mix(AudioFrame *p_buffer, float p_rate_scale, int p_frames) override;
};

// The synth playback as played again on the synth's own node (see above).
class SynthDriverPlayback : public AudioStreamPlayback {
	GDCLASS(SynthDriverPlayback, AudioStreamPlayback);

	bool active = false;

protected:
	static void _bind_methods() {}

public:
	Ref<SynthAudioStreamPlayback> source;
	uint64_t number = 0; // Only the source's current driver renders

	SynthDriverPlayback();
	~SynthDriverPlayback();

	virtual void _start(double p_from_pos) override;
	virtual void _stop() override { active = false; }
	virtual bool _is_playing() const override { return active; }
	virtual double _get_playback_position() const override;
	virtual void _seek(double p_time) override {}
	virtual int _mix(AudioFrame *p_buffer, float p_rate_scale, int p_frames) override;

	// Call when the extension shuts down, as SynthAudioStreamPlayback::keep_remaining_alive().
	static void keep_remaining_alive();
};

} // namespace godot

#endif // SYNTH_SPEAKER_H
