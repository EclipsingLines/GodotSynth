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
	int frames = 0;

	bool is_stereo() const { return !right.empty(); }

	// Both sides again, each value the mean of 2, 4, 8 or 16 frames: grains are
	// lined up on these, which keeps the search short. Made as engines ask.
	static constexpr int COARSE_LEVELS = 4;
	mutable std::vector<float> coarse_left[COARSE_LEVELS];
	mutable std::vector<float> coarse_right[COARSE_LEVELS];
	// The level (0 for 2 frames, -1 for none) for a file of p_rate: the means
	// then come 5.5 to 11 thousand times a second.
	static int coarse_level(double p_rate);
	// Not the audio thread, one call at a time. A level that is made never changes.
	void prepare_coarse(int p_level) const;

	// Not the audio thread, one call at a time. The samples of a WAV stream,
	// scaled as Godot plays them; null if it has none that can be read. Streams
	// with the same content share one buffer. Whoever holds the last reference
	// frees it: a configuration or an engine, both of which are destroyed on the
	// main thread.
	static std::shared_ptr<const SampleData> decode(const Ref<AudioStreamWAV> &p_stream);
};

} // namespace godot

#endif // SAMPLE_DATA_H
