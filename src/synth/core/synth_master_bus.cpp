#include "synth_master_bus.h"
#include "ref_swap.h"
#include "output_stage.h"

namespace godot {

SynthMasterBus::SynthMasterBus() {
	context.instantiate();
	context->note_on(60.0f, 1.0f);
}

Ref<EffectChain> SynthMasterBus::prepare_chain(const Ref<EffectChain> &p_source, float p_sample_rate, float &r_tail_seconds) {
	r_tail_seconds = 0.0f;
	if (p_source.is_null() || p_source->get_effects().is_empty()) {
		return Ref<EffectChain>();
	}

	Ref<EffectChain> copy = p_source->duplicate();
	copy->set_sample_rate(p_sample_rate);
	copy->prepare_stereo();

	// Run one silent frame and the tail query here, on the main thread, so
	// the effects' first parameter lookups (which allocate once) don't happen
	// on the audio thread. Then clear any state that frame left behind.
	Ref<SynthNoteContext> warmup;
	warmup.instantiate();
	warmup->note_on(60.0f, 1.0f);
	float left = 0.0f;
	float right = 0.0f;
	copy->process_stereo(left, right, warmup);
	r_tail_seconds = copy->get_tail_length();
	copy->reset();

	return copy;
}

void SynthMasterBus::swap_chain(Ref<EffectChain> &p_chain, float p_tail_seconds, float p_sample_rate) {
	synth_swap_refs(chain, p_chain); // The previous chain goes back to the caller
	idle();
	tail_frames = (int64_t)(MAX(0.0f, p_tail_seconds) * p_sample_rate);
	tail_frames_left = 0;
	tail_bpm = SynthTempo::DEFAULT_BPM; // prepare_chain() measured at this
}

void SynthMasterBus::parameters_moved(float p_sample_rate) {
	if (chain.is_null()) {
		return;
	}
	const int64_t frames = (int64_t)(MAX(0.0f, chain->get_tail_length()) * p_sample_rate);
	if (frames > tail_frames) {
		if (tail_frames_left > 0) {
			tail_frames_left += frames - tail_frames;
		}
		tail_frames = frames;
	}
}

void SynthMasterBus::follow_tempo(const SynthBeatClock &p_clock) {
	context->set_beat_clock(p_clock);
	if (chain.is_valid()) {
		chain->set_tempo(p_clock.tempo.bpm);
		// An echo that got longer makes the tail longer.
		if (p_clock.tempo.bpm != tail_bpm) {
			tail_bpm = p_clock.tempo.bpm;
			parameters_moved((float)p_clock.rate);
		}
	}
}

bool SynthMasterBus::has_chain() const {
	return chain.is_valid();
}

bool SynthMasterBus::is_ringing() const {
	return chain.is_valid() && tail_frames_left > 0;
}

void SynthMasterBus::flush() {
	if (chain.is_valid()) {
		chain->reset_realtime();
	}
	// The voice that ran away is gone, so give the chain another chance. One
	// that is unstable by itself trips again.
	idle();
}

void SynthMasterBus::silence() {
	flush();
	tail_frames_left = 0;
}

void SynthMasterBus::idle() {
	bypassed = false;
	bad_frames = 0;
	clean_seconds = 0.0;
}

int SynthMasterBus::copy_dry(const float *p_mono, float *r_left, float *r_right, int p_frames, const float *p_side_left, const float *p_side_right) const {
	for (int i = 0; i < p_frames; i++) {
		r_left[i] = p_mono[i];
		r_right[i] = p_mono[i];
	}
	if (p_side_left != nullptr) {
		for (int i = 0; i < p_frames; i++) {
			r_left[i] += p_side_left[i];
			r_right[i] += p_side_right[i];
		}
	}
	return OutputStage::silence_non_finite(r_left, p_frames) + OutputStage::silence_non_finite(r_right, p_frames);
}

int SynthMasterBus::process(const float *p_mono, float *r_left, float *r_right, int p_frames, double p_start_time, double p_seconds_per_frame, bool p_voices_playing,
		const float *p_side_left, const float *p_side_right) {
	if (chain.is_null() || bypassed) {
		return copy_dry(p_mono, r_left, r_right, p_frames, p_side_left, p_side_right);
	}

	EffectChain *fx = chain.ptr();
	SynthNoteContext *ctx = context.ptr();
	double time = p_start_time;
	for (int i = 0; i < p_frames; i++) {
		ctx->update_time(time);
		float left = p_mono[i];
		float right = p_mono[i];
		if (p_side_left != nullptr) {
			left += p_side_left[i];
			right += p_side_right[i];
		}
		fx->process_stereo(left, right, context);
		r_left[i] = left;
		r_right[i] = right;
		time += p_seconds_per_frame;
	}

	if (p_voices_playing) {
		tail_frames_left = tail_frames;
	} else {
		tail_frames_left = MAX((int64_t)0, tail_frames_left - p_frames);
	}

	// Once per block, not per sample: a source that stays NaN would otherwise
	// clear the delay lines on every sample.
	const EffectChain::Levels levels = fx->take_levels();
	int bad = OutputStage::silence_non_finite(r_left, p_frames) + OutputStage::silence_non_finite(r_right, p_frames);
	if (bad == 0 && !levels.non_finite && !levels.runaway) {
		if (bad_frames > 0) {
			clean_seconds += p_frames * p_seconds_per_frame;
			if (clean_seconds >= 1.0) {
				bad_frames = 0;
			}
		}
		return 0;
	}

	fx->reset_realtime();
	clean_seconds = 0.0;
	bad_frames = MIN(bad_frames + p_frames, BAD_FRAMES_TO_BYPASS);
	if (levels.runaway || bad_frames >= BAD_FRAMES_TO_BYPASS) {
		bypassed = true;
		tail_frames_left = 0;
		copy_dry(p_mono, r_left, r_right, p_frames, p_side_left, p_side_right);
		return 2 * p_frames;
	}
	if (bad == 0) {
		// Only between the effects: what came out is not to be trusted either.
		for (int i = 0; i < p_frames; i++) {
			r_left[i] = 0.0f;
			r_right[i] = 0.0f;
		}
		bad = 2 * p_frames;
	}
	return bad;
}

} // namespace godot
