#include "sample_data.h"
#include <cstdint>
#include <map>
#include <tuple>

// qoa.h is C: it takes malloc()'s void pointer as any other.
namespace {
struct QoaMemory {
	void *at;
	template <typename T>
	operator T *() const { return static_cast<T *>(at); }
};
} // namespace

#define QOA_IMPLEMENTATION
#define QOA_NO_STDIO
#define QOA_MALLOC(sz) \
	QoaMemory { malloc(sz) }
#define QOA_FREE(p) free(p)
#include "../ext/qoa.h"

namespace godot {

namespace {

// As Godot's playback: 16 bit full scale is 32767.
constexpr float FULL_SCALE = 32767.0f;

constexpr int IMA_STEPS[89] = {
	7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97,
	107, 118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658, 724, 796,
	876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428,
	4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899, 15289, 16818, 18500, 20350,
	22385, 24623, 27086, 29794, 32767
};
constexpr int IMA_INDEX[8] = { -1, -1, -1, -1, 2, 4, 6, 8 };

// Four bits a sample, low nibble first, no header; a stereo file alternates a
// byte of each side.
void decode_ima(const uint8_t *p_data, int p_channel, int p_channels, std::vector<float> &r_out) {
	int predictor = 0;
	int index = 0;
	for (size_t i = 0; i < r_out.size(); i++) {
		const uint8_t byte = p_data[(i >> 1) * p_channels + p_channel];
		const int nibble = (i & 1) ? byte >> 4 : byte & 0xf;
		const int step = IMA_STEPS[index];
		index = CLAMP(index + IMA_INDEX[nibble & 7], 0, 88);
		int diff = step >> 3;
		if (nibble & 1) {
			diff += step >> 2;
		}
		if (nibble & 2) {
			diff += step >> 1;
		}
		if (nibble & 4) {
			diff += step;
		}
		predictor = CLAMP(predictor + ((nibble & 8) ? -diff : diff), -32768, 32767);
		r_out[i] = (float)predictor / FULL_SCALE;
	}
}

bool decode_qoa(const uint8_t *p_data, int p_size, int p_channels, SampleData &r_out) {
	qoa_desc desc = {};
	unsigned int at = qoa_decode_header(p_data, p_size, &desc);
	// A sample takes at least 3.2 bits: a header that promises more is broken.
	if (at == 0 || (int)desc.channels != p_channels || (uint64_t)desc.samples * p_channels > (uint64_t)p_size * 8 / 3) {
		return false;
	}
	r_out.left.resize(desc.samples);
	r_out.right.resize(p_channels == 2 ? desc.samples : 0);
	std::vector<short> buffer((size_t)QOA_FRAME_LEN * p_channels);
	unsigned int done = 0;
	while (done < desc.samples && at < (unsigned int)p_size) {
		// qoa_decode_frame() trusts the frame's own numbers: a broken file
		// could make it write or read past the end.
		const unsigned int left_over = p_size - at;
		if (left_over < 8) {
			break;
		}
		const int samples = (p_data[at + 4] << 8) | p_data[at + 5];
		const int frame_size = (p_data[at + 6] << 8) | p_data[at + 7];
		const int slices = (frame_size - 8 - QOA_LMS_LEN * 4 * p_channels) / 8;
		if (samples > (int)QOA_FRAME_LEN || frame_size > (int)left_over || slices < (samples + QOA_SLICE_LEN - 1) / QOA_SLICE_LEN * p_channels) {
			break;
		}
		unsigned int length = 0;
		const unsigned int size = qoa_decode_frame(p_data + at, p_size - at, &desc, buffer.data(), &length);
		if (size == 0 || length == 0 || (int)desc.channels != p_channels) {
			break;
		}
		at += size;
		for (unsigned int i = 0; i < length && done < r_out.left.size(); i++, done++) {
			r_out.left[done] = (float)buffer[i * p_channels] / FULL_SCALE;
			if (p_channels == 2) {
				r_out.right[done] = (float)buffer[i * p_channels + 1] / FULL_SCALE;
			}
		}
	}
	r_out.left.resize(done);
	r_out.right.resize(p_channels == 2 ? done : 0);
	return done > 0;
}

uint64_t hash_bytes(const uint8_t *p_data, int64_t p_size) {
	uint64_t hash = 0xcbf29ce484222325ull;
	for (int64_t i = 0; i < p_size; i++) {
		hash = (hash ^ p_data[i]) * 0x100000001b3ull;
	}
	return hash;
}

} // namespace

int SampleData::coarse_level(double p_rate) {
	int level = -1;
	while (level + 1 < COARSE_LEVELS && p_rate >= 11000.0 * (double)(1 << (level + 1))) {
		level++;
	}
	return level;
}

void SampleData::prepare_coarse(int p_level) const {
	if (p_level < 0 || p_level >= COARSE_LEVELS || !coarse_left[p_level].empty()) {
		return;
	}
	const int size = 1 << (p_level + 1);
	const auto average = [&](const std::vector<float> &p_from, std::vector<float> &r_to) {
		r_to.resize((p_from.size() + size - 1) / size);
		for (size_t i = 0; i < r_to.size(); i++) {
			const size_t end = MIN((i + 1) * size, p_from.size());
			float sum = 0.0f;
			for (size_t k = i * size; k < end; k++) {
				sum += p_from[k];
			}
			r_to[i] = sum / (float)(end - i * size);
		}
	};
	if (is_stereo()) {
		average(right, coarse_right[p_level]);
	}
	average(left, coarse_left[p_level]);
}

std::shared_ptr<const SampleData> SampleData::decode(const Ref<AudioStreamWAV> &p_stream) {
	if (p_stream.is_null()) {
		return nullptr;
	}
	const PackedByteArray bytes = p_stream->get_data();
	const int64_t size = bytes.size();
	const int channels = p_stream->is_stereo() ? 2 : 1;
	const int format = (int)p_stream->get_format();
	// A few hours at most: frames are counted in an int.
	if (size <= 0 || size > (1 << 29)) {
		return nullptr;
	}

	// By content: a sound loaded twice is decoded once, and new data is new.
	using Key = std::tuple<uint64_t, int64_t, int, int>;
	static std::map<Key, std::weak_ptr<const SampleData>> cache;
	const Key key(hash_bytes(bytes.ptr(), size), size, format, channels);
	for (auto it = cache.begin(); it != cache.end();) {
		it = it->second.expired() ? cache.erase(it) : std::next(it);
	}
	const auto found = cache.find(key);
	if (found != cache.end()) {
		return found->second.lock();
	}

	std::shared_ptr<SampleData> data = std::make_shared<SampleData>();
	const uint8_t *in = bytes.ptr();
	switch (format) {
		case AudioStreamWAV::FORMAT_8_BITS:
		case AudioStreamWAV::FORMAT_16_BITS: {
			const int width = format == AudioStreamWAV::FORMAT_16_BITS ? 2 : 1;
			const size_t frames = (size_t)(size / (width * channels));
			data->left.resize(frames);
			data->right.resize(channels == 2 ? frames : 0);
			for (size_t i = 0; i < frames; i++) {
				for (int c = 0; c < channels; c++) {
					const uint8_t *at = in + (i * channels + c) * width;
					const int value = width == 2 ? (int16_t)(at[0] | (at[1] << 8)) : (int8_t)at[0] * 256;
					(c == 0 ? data->left : data->right)[i] = (float)value / FULL_SCALE;
				}
			}
		} break;
		case AudioStreamWAV::FORMAT_IMA_ADPCM: {
			const size_t frames = (size_t)(size / channels) * 2;
			data->left.resize(frames);
			data->right.resize(channels == 2 ? frames : 0);
			decode_ima(in, 0, channels, data->left);
			if (channels == 2) {
				decode_ima(in, 1, channels, data->right);
			}
		} break;
		case AudioStreamWAV::FORMAT_QOA:
			if (!decode_qoa(in, (int)size, channels, *data)) {
				return nullptr;
			}
			break;
		default:
			return nullptr;
	}
	data->frames = (int)data->left.size();
	if (data->frames == 0) {
		return nullptr;
	}
	cache[key] = data;
	return data;
}

} // namespace godot
