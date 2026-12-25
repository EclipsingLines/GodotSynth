#ifndef SAMPLE_DATA_H
#define SAMPLE_DATA_H

#include <godot_cpp/classes/audio_stream_wav.hpp>
#include <memory>
#include <vector>

namespace godot {

// A recording, decoded to floats. Never changed once made.
struct SampleData {
	std::vector<float> left;
	std::vector<float> right; // Empty for a mono file.
	double rate = 44100.0;
	int frames = 0;

	bool is_stereo() const { return !right.empty(); }

	// Not the audio thread, one call at a time. The samples of a WAV stream, scaled as Godot plays them;
	// null if it has none that can be read. Streams with the same content share
	// one buffer. Whoever holds the last reference frees it: a configuration or
	// an engine, both of which are destroyed on the main thread.
	static std::shared_ptr<const SampleData> decode(const Ref<AudioStreamWAV> &p_stream);
};

} // namespace godot

#endif // SAMPLE_DATA_H
