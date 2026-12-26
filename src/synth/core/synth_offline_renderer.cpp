#include "synth_offline_renderer.h"
#include "rt_check.h"
#include "audio_stream_generator_engine.h"
#include "denormal_guard.h"
#include "engine_factory.h"
#include "output_stage.h"
#include "synth_audio_stream_playback.h"
#include "synth_configuration.h"
#include "synth_macros.h"
#include "synth_master_bus.h"
#include "synth_note_context.h"
#include "synth_voice.h"
#include <atomic>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>
#include <vector>

namespace godot {

namespace {

std::atomic<int64_t> offline_non_finite_samples{ 0 };

// Renders one voice into a new buffer. With r_master_flushes, the voice is
// screened block by block as the live mix does, and the start of every block in
// which the live mix would flush the master effects is appended to it.
PackedFloat32Array render_voice(const Ref<SynthConfiguration> &p_config, float p_note, float p_velocity, double p_duration, double p_release_at, float p_sample_rate, int p_block_size, double p_tempo, std::vector<int64_t> *r_master_flushes, PackedFloat32Array *r_right = nullptr);

} // namespace

int64_t SynthOfflineRenderer::get_non_finite_sample_count() {
	return offline_non_finite_samples.load(std::memory_order_relaxed);
}

void SynthOfflineRenderer::_bind_methods() {
	ClassDB::bind_static_method("SynthOfflineRenderer",
			D_METHOD("render_note", "config", "note", "velocity", "duration", "release_at", "sample_rate", "block_size", "tempo"),
			&SynthOfflineRenderer::render_note, DEFVAL(-1.0), DEFVAL(44100.0f), DEFVAL(512), DEFVAL(120.0));
	ClassDB::bind_static_method("SynthOfflineRenderer",
			D_METHOD("render_note_stereo", "config", "note", "velocity", "duration", "release_at", "sample_rate", "block_size", "tempo"),
			&SynthOfflineRenderer::render_note_stereo, DEFVAL(-1.0), DEFVAL(44100.0f), DEFVAL(512), DEFVAL(120.0));
	ClassDB::bind_static_method("SynthOfflineRenderer", D_METHOD("get_non_finite_sample_count"), &SynthOfflineRenderer::get_non_finite_sample_count);
}

PackedVector2Array SynthOfflineRenderer::render_note_stereo(const Ref<SynthConfiguration> &p_config, float p_note, float p_velocity, double p_duration, double p_release_at, float p_sample_rate, int p_block_size, double p_tempo) {
	const ScopedDenormalGuard denormal_guard;
	PackedVector2Array output;
	std::vector<int64_t> master_flushes;
	ERR_FAIL_COND_V_MSG(!SynthTempo::is_valid(p_tempo), output, "SynthOfflineRenderer: tempo must be between 1 and 1000 BPM.");
	// The guards count blocks, so render no longer ones than the live mix does.
	p_block_size = MIN(p_block_size, (int)SynthAudioStreamPlayback::MIX_CHUNK);
	PackedFloat32Array right_side;
	PackedFloat32Array mono = render_voice(p_config, p_note, p_velocity, p_duration, p_release_at, p_sample_rate, p_block_size, p_tempo, &master_flushes, &right_side);
	if (mono.is_empty()) {
		return output;
	}

	// The same master bus the playback uses, fed with the voice mix.
	SynthMasterBus bus;
	float tail_seconds = 0.0f;
	Ref<EffectChain> chain = SynthMasterBus::prepare_chain(p_config->get_master_effect_chain(), p_sample_rate, tail_seconds);
	synth_bind_macros(chain, synth_default_macros(p_config));
	// The master chain follows the same voice mix, fed as the chain goes.
	const std::shared_ptr<SynthLevelTap> levels = std::make_shared<SynthLevelTap>();
	synth_bind_levels(chain, levels);
	bus.change_chain(chain, tail_seconds, p_sample_rate);

	const float headroom = OutputStage::headroom_to_gain(p_config->get_headroom_db());
	const bool soft = p_config->get_soft_clip();

	const int64_t total = mono.size();
	output.resize(total);
	Vector2 *dst = output.ptrw();
	const float *src = mono.ptr();
	// A stereo voice reaches the bus as two sides beside a silent mono mix, as
	// in the playback.
	const float *side_left = nullptr;
	const float *side_right = nullptr;
	std::vector<float> silence;
	if (!right_side.is_empty()) {
		silence.assign(p_block_size, 0.0f);
		side_left = src;
		side_right = right_side.ptr();
	}
	std::vector<float> left(p_block_size);
	std::vector<float> right(p_block_size);
	const double seconds_per_sample = 1.0 / (double)p_sample_rate;

	SynthTempo tempo;
	tempo.bpm = p_tempo;
	size_t next_flush = 0;
	int64_t done = 0;
	while (done < total) {
		int frames = (int)MIN((int64_t)p_block_size - done % p_block_size, total - done);
		frames = (int)MIN((int64_t)frames, SynthNoteContext::STREAM_STEP - done % SynthNoteContext::STREAM_STEP);
		// A flush can be at a note-off inside a block.
		if (next_flush < master_flushes.size() && master_flushes[next_flush] > done) {
			frames = (int)MIN((int64_t)frames, master_flushes[next_flush] - done);
		}
		if (next_flush < master_flushes.size() && master_flushes[next_flush] == done) {
			bus.flush();
			next_flush++;
		}
		bus.follow_tempo({ tempo, (double)done * seconds_per_sample, done, p_sample_rate });
		if (!levels->is_empty()) {
			if (side_left != nullptr) {
				levels->feed(silence.data(), side_left + done, side_right + done, frames, done, p_sample_rate);
			} else {
				levels->feed(src + done, nullptr, nullptr, frames, done, p_sample_rate);
			}
			bus.get_context_ptr()->level_map = { done, (double)done * seconds_per_sample, p_sample_rate };
		}
		int bad = 0;
		{
			const ScopedRealtime realtime;
			bad = bus.process(side_left != nullptr ? silence.data() : src + done, left.data(), right.data(), frames, (double)done * seconds_per_sample, seconds_per_sample, true,
				side_left != nullptr ? side_left + done : nullptr, side_right != nullptr ? side_right + done : nullptr);
		}
		if (bad > 0) {
			offline_non_finite_samples.fetch_add(bad, std::memory_order_relaxed);
		}
		for (int i = 0; i < frames; i++) {
			float l = left[i] * headroom;
			float r = right[i] * headroom;
			if (soft) {
				l = OutputStage::soft_clip(l);
				r = OutputStage::soft_clip(r);
			}
			dst[done + i] = Vector2(l, r);
		}
		done += frames;
	}

	return output;
}

PackedFloat32Array SynthOfflineRenderer::render_note(const Ref<SynthConfiguration> &p_config, float p_note, float p_velocity, double p_duration, double p_release_at, float p_sample_rate, int p_block_size, double p_tempo) {
	const ScopedDenormalGuard denormal_guard;
	ERR_FAIL_COND_V_MSG(!SynthTempo::is_valid(p_tempo), PackedFloat32Array(), "SynthOfflineRenderer: tempo must be between 1 and 1000 BPM.");
	// Unguarded: these are the samples exactly as the voice produces them.
	return render_voice(p_config, p_note, p_velocity, p_duration, p_release_at, p_sample_rate, p_block_size, p_tempo, nullptr);
}

namespace {

PackedFloat32Array render_voice(const Ref<SynthConfiguration> &p_config, float p_note, float p_velocity, double p_duration, double p_release_at, float p_sample_rate, int p_block_size, double p_tempo, std::vector<int64_t> *r_master_flushes, PackedFloat32Array *r_right) {
	PackedFloat32Array output;
	ERR_FAIL_COND_V_MSG(p_config.is_null(), output, "SynthOfflineRenderer: config is null.");
	ERR_FAIL_COND_V_MSG(p_sample_rate <= 0.0f, output, "SynthOfflineRenderer: sample_rate must be positive.");
	ERR_FAIL_COND_V_MSG(p_block_size <= 0, output, "SynthOfflineRenderer: block_size must be positive.");
	ERR_FAIL_COND_V_MSG(p_duration <= 0.0, output, "SynthOfflineRenderer: duration must be positive.");

	Ref<AudioStreamGeneratorEngine> engine = EngineFactory::create_engine_from_config(p_config);
	ERR_FAIL_COND_V_MSG(engine.is_null(), output, "SynthOfflineRenderer: the configuration produced no engine.");
	engine->set_sample_rate(p_sample_rate);
	synth_bind_macros(engine, synth_default_macros(p_config));
	const std::shared_ptr<SynthLevelTap> levels = std::make_shared<SynthLevelTap>();
	synth_bind_levels(engine, levels);
	if (!levels->is_empty()) {
		// Longer blocks would read levels that are not measured yet.
		p_block_size = MIN(p_block_size, (int)SynthAudioStreamPlayback::MIX_CHUNK);
	}

	Ref<SynthVoice> voice;
	voice.instantiate();
	voice->set_engine(engine);

	Ref<SynthNoteContext> context;
	context.instantiate();
	context->set_voice_id(1); // As the first note of a player or a mixer
	voice->start(context);
	context->note_on(p_note, p_velocity);
	context->level_map = { 0, context->get_absolute_time(), p_sample_rate };

	const int64_t total = (int64_t)(p_duration * (double)p_sample_rate);
	output.resize(total);
	float *dst = output.ptrw();
	// The right side of a stereo voice. Without r_right the mean of the two comes out.
	PackedFloat32Array own_right;
	PackedFloat32Array *right_side = r_right != nullptr ? r_right : &own_right;
	float *right = nullptr;
	if (voice->is_stereo()) {
		right_side->resize(total);
		right = right_side->ptrw();
	}

	const double seconds_per_sample = 1.0 / (double)p_sample_rate;
	// The first sample at or after release_at, as the mixer's note-off frame.
	int64_t release_frame = -1;
	if (p_release_at >= 0.0 && p_release_at < p_duration) {
		release_frame = (int64_t)Math::ceil(p_release_at * (double)p_sample_rate - 1.0e-6);
	}
	SynthTempo tempo;
	tempo.bpm = p_tempo;
	int64_t written = 0;
	while (written < total) {
		// Blocks of p_block_size, split at the note-off like the mixer's.
		int frames = (int)MIN((int64_t)p_block_size - written % p_block_size, total - written);
		frames = (int)MIN((int64_t)frames, SynthNoteContext::STREAM_STEP - written % SynthNoteContext::STREAM_STEP);
		if (release_frame > written) {
			frames = (int)MIN((int64_t)frames, release_frame - written);
		}
		const double block_start = (double)written * seconds_per_sample;

		if (written == release_frame) {
			context->note_off(context->get_absolute_time());
		}

		{
			const ScopedRealtime realtime; // What a playback's mix runs for a voice
			voice->follow_tempo(tempo, written, p_sample_rate);
			voice->render(dst + written, frames, block_start, right != nullptr ? right + written : nullptr);
		}
		if (r_master_flushes) {
			bool flush = false;
			const int bad = voice->screen(dst + written, frames, flush, right != nullptr ? right + written : nullptr);
			if (flush) {
				r_master_flushes->push_back(written);
			}
			if (bad > 0) {
				offline_non_finite_samples.fetch_add(bad, std::memory_order_relaxed);
			}
		}
		if (!levels->is_empty()) {
			if (right != nullptr) {
				const std::vector<float> silence(frames, 0.0f);
				levels->feed(silence.data(), dst + written, right + written, frames, written, p_sample_rate);
			} else {
				levels->feed(dst + written, nullptr, nullptr, frames, written, p_sample_rate);
			}
		}
		written += frames;
	}

	if (right != nullptr && r_right == nullptr) {
		for (int64_t i = 0; i < total; i++) {
			dst[i] = 0.5f * (dst[i] + right[i]);
		}
	}
	return output;
}

} // namespace

} // namespace godot
