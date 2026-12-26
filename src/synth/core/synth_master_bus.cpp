#include "synth_master_bus.h"
#include "output_stage.h"
#include <cmath>
#include <utility>

namespace godot {

SynthMasterBus::SynthMasterBus() {
	dry = Share{ 1.0f, 1.0f };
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

int64_t SynthMasterBus::to_frames(float p_seconds, float p_rate) {
	// Written so that NaN lands on 0; an endless tail is an hour.
	return p_seconds > 0.0f ? (int64_t)(MIN(p_seconds, 3600.0f) * p_rate) : 0;
}

bool SynthMasterBus::is_changing() const {
	return fade_total > 0 || has_waiting || outgoing[0].active || outgoing[1].active;
}

float SynthMasterBus::share_at(const Share &p_share, int64_t p_offset) const {
	const int64_t pos = fade_pos + p_offset;
	return pos >= fade_total ? p_share.to : p_share.from + (p_share.to - p_share.from) * (float)((double)pos / (double)fade_total);
}

void SynthMasterBus::settle_shares() {
	const auto settle = [this](Share &r_share) {
		r_share.from = r_share.to = share_at(r_share, 0);
	};
	settle(share);
	settle(dry);
	for (Outgoing &old : outgoing) {
		settle(old.share);
	}
	fade_pos = 0;
	fade_total = 0;
}

void SynthMasterBus::finish_change() {
	if (has_waiting) {
		has_waiting = false;
		std::swap(chain, waiting); // The one before stays in `waiting`
		tail_frames = to_frames(waiting_tail, rate);
		tail_frames_left = 0;
		tail_bpm = SynthTempo::DEFAULT_BPM;
		ran = false;
		screen = Screen();
		if (chain.is_valid()) {
			tail_frames = MAX(tail_frames, to_frames(chain->get_tail_length(), rate));
		}
	}
	for (Outgoing &old : outgoing) {
		old.active = false;
		old.share = Share();
		old.kill_left = 0;
	}
	share = Share{ chain.is_valid() ? 1.0f : 0.0f, chain.is_valid() ? 1.0f : 0.0f };
	dry = Share{ chain.is_valid() ? 0.0f : 1.0f, chain.is_valid() ? 0.0f : 1.0f };
	fade_pos = 0;
	fade_total = 0;
}

// Something sounds or may be about to again. When in doubt, it does: a fade
// from silence harms nothing.
bool SynthMasterBus::is_live() const {
	if (is_changing()) {
		return true;
	}
	// Before the first sound a chain has to be there from the first sample.
	return quiet_frames != NEVER && (voices_last || quiet_frames <= MAX(get_tail_frames(), GRACE_FRAMES));
}

void SynthMasterBus::count_quiet(const float *p_mono, const float *p_side_left, const float *p_side_right, int p_frames) {
	// From the end: a sounding mix is seen at once.
	for (int i = p_frames - 1; i >= 0; i--) {
		if (p_mono[i] != 0.0f || (p_side_left != nullptr && (p_side_left[i] != 0.0f || p_side_right[i] != 0.0f))) {
			quiet_frames = p_frames - 1 - i;
			return;
		}
	}
	quiet_frames = MIN(quiet_frames + p_frames, NEVER);
}

void SynthMasterBus::change_chain(Ref<EffectChain> &p_chain, float p_tail_seconds, float p_sample_rate, int64_t p_fade_frames) {
	rate = p_sample_rate;
	if (!is_live()) {
		// Nothing has sounded: there is nothing to fade from.
		finish_change();
		std::swap(chain, p_chain);
		screen = Screen();
		ran = false;
		tail_frames = to_frames(p_tail_seconds, rate);
		tail_frames_left = 0;
		tail_bpm = SynthTempo::DEFAULT_BPM; // prepare_chain() measured at this
		finish_change();
		return;
	}
	if (chain.is_null() && p_chain.is_null() && !is_changing()) {
		return;
	}
	const int64_t fade = MAX(p_fade_frames, MAX((int64_t)1, to_frames(SWITCH_SECONDS, rate)));
	if (has_waiting) {
		// The one that waited was never heard.
		std::swap(waiting, p_chain);
		waiting_tail = p_tail_seconds;
		waiting_fade = fade;
		return;
	}
	if (chain.is_valid() && ran && !screen.bypassed && outgoing[0].active && outgoing[1].active) {
		// No room: the oldest goes, over a few milliseconds, its share of the
		// input moving to the chain in use. The new one follows.
		settle_shares();
		Outgoing &oldest = outgoing[0].order < outgoing[1].order ? outgoing[0] : outgoing[1];
		share.to = share.from + oldest.share.from;
		oldest.share.to = 0.0f;
		kill_total = (int)MAX((int64_t)1, to_frames(KILL_SECONDS, rate));
		oldest.kill_left = kill_total;
		fade_total = kill_total;
		has_waiting = true;
		std::swap(waiting, p_chain);
		waiting_tail = p_tail_seconds;
		waiting_fade = fade;
		return;
	}
	start_change(p_chain, p_tail_seconds, fade);
}

// Needs a free slot if `chain` has to ring out.
void SynthMasterBus::start_change(Ref<EffectChain> &p_chain, float p_tail_seconds, int64_t p_fade_frames) {
	settle_shares();
	if (chain.is_valid() && ran && !screen.bypassed) {
		Outgoing &old = outgoing[outgoing[0].active ? 1 : 0];
		const int64_t tail = MAX(tail_frames, to_frames(chain->get_tail_length(), rate));
		const int64_t longest = to_frames(MAX_RING_SECONDS, rate);
		old.ring = CLAMP(tail, MAX((int64_t)1, to_frames(MIN_RING_SECONDS, rate)), longest);
		// The last quarter fades out, at most CAP_FADE_SECONDS: nothing is left
		// of a tail that decays by then, and one that does not is not cut.
		const int64_t shortest = MIN(old.ring, to_frames(END_FADE_SECONDS, rate));
		old.end_fade = MAX((int64_t)1, CLAMP(old.ring / 4, shortest, MAX(shortest, to_frames(CAP_FADE_SECONDS, rate))));
		old.left = 0;
		old.share = share;
		old.screen = screen;
		old.kill_left = 0;
		old.order = ++retired;
		old.active = true;
		std::swap(old.chain, chain); // `chain` holds what the slot was done with
		share = Share();
	} else if (screen.bypassed) {
		// Left out, so the voices were passing through dry.
		dry.from += share.from;
		share = Share();
	}
	// A chain that never processed a frame is simply replaced.
	std::swap(chain, p_chain);
	if (chain.is_null()) {
		dry.from += share.from;
		share = Share();
		dry.to = 1.0f;
	} else {
		share.to = 1.0f;
		dry.to = 0.0f;
	}
	fade_total = p_fade_frames;
	for (Outgoing &old : outgoing) {
		old.share.to = 0.0f;
		if (old.active && old.share.from > 0.0f) {
			old.left = MAX(old.left, p_fade_frames + old.ring);
		}
	}
	screen = Screen();
	ran = false;
	tail_frames = to_frames(p_tail_seconds, rate);
	if (chain.is_valid()) {
		tail_frames = MAX(tail_frames, to_frames(chain->get_tail_length(), rate));
	}
	tail_frames_left = 0;
	tail_bpm = SynthTempo::DEFAULT_BPM;
}

void SynthMasterBus::parameters_moved(float p_sample_rate) {
	if (chain.is_null()) {
		return;
	}
	const int64_t frames = to_frames(chain->get_tail_length(), p_sample_rate);
	if (frames > tail_frames) {
		if (tail_frames_left > 0) {
			tail_frames_left += frames - tail_frames;
		}
		tail_frames = frames;
	}
}

void SynthMasterBus::follow_tempo(const SynthBeatClock &p_clock) {
	context->set_beat_clock(p_clock);
	for (Outgoing &old : outgoing) {
		if (old.active) {
			old.chain->set_tempo(p_clock.tempo.bpm);
		}
	}
	if (has_waiting && waiting.is_valid()) {
		waiting->set_tempo(p_clock.tempo.bpm);
	}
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
	return (chain.is_valid() && tail_frames_left > 0) || is_changing();
}

float SynthMasterBus::get_echo_gap() const {
	float gap = chain.is_valid() && !screen.bypassed ? chain->get_echo_gap() : 0.0f;
	for (const Outgoing &old : outgoing) {
		if (old.active) {
			gap = MAX(gap, old.chain->get_echo_gap());
		}
	}
	return gap;
}

int64_t SynthMasterBus::get_tail_frames() const {
	int64_t frames = chain.is_valid() && !screen.bypassed ? tail_frames : 0;
	for (const Outgoing &old : outgoing) {
		if (old.active) {
			frames = MAX(frames, old.ring);
		}
	}
	return frames;
}

void SynthMasterBus::flush() {
	finish_change();
	if (chain.is_valid()) {
		chain->reset_realtime();
	}
	// The voice that ran away is gone, so give the chain another chance. One
	// that is unstable by itself trips again.
	screen = Screen();
}

void SynthMasterBus::silence() {
	flush();
	tail_frames_left = 0;
	quiet_frames = NEVER;
	voices_last = false;
}

void SynthMasterBus::idle(int p_frames) {
	screen = Screen();
	quiet_frames = MIN(quiet_frames + p_frames, NEVER);
	voices_last = false;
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

// NaN/inf in a chain's block, between its effects or a runaway: what main
// does about it. r_dry: the chain has just been left out, so its input has to
// take its place. Returns how many samples were silenced or discarded.
int SynthMasterBus::screen_block(Screen &r_screen, EffectChain *p_chain, float *r_left, float *r_right, int p_frames, double p_seconds_per_frame, bool &r_dry) {
	r_dry = false;
	const EffectChain::Levels levels = p_chain->take_levels();
	int bad = OutputStage::silence_non_finite(r_left, p_frames) + OutputStage::silence_non_finite(r_right, p_frames);
	if (bad == 0 && !levels.non_finite && !levels.runaway) {
		if (r_screen.bad_frames > 0) {
			r_screen.clean_seconds += p_frames * p_seconds_per_frame;
			if (r_screen.clean_seconds >= 1.0) {
				r_screen.bad_frames = 0;
			}
		}
		return 0;
	}

	p_chain->reset_realtime();
	r_screen.clean_seconds = 0.0;
	r_screen.bad_frames = MIN(r_screen.bad_frames + p_frames, BAD_FRAMES_TO_BYPASS);
	if (levels.runaway || r_screen.bad_frames >= BAD_FRAMES_TO_BYPASS) {
		r_screen.bypassed = true;
		r_dry = true;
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

// A chain runs on to the STREAM_STEP-th frame at or after the end of its tail,
// measured from the one at or after the last voice: that far in blocks of that
// length, and no other way in shorter ones.
void SynthMasterBus::count_down(int p_frames, bool p_voices_playing, int p_to_step) {
	if (p_voices_playing) {
		tail_frames_left = tail_frames + p_to_step;
	} else if (tail_frames_left > 0) {
		tail_frames_left = MAX(tail_frames_left - p_frames, (int64_t)p_to_step);
	}
}

int SynthMasterBus::process(const float *p_mono, float *r_left, float *r_right, int p_frames, double p_start_time, double p_seconds_per_frame, bool p_voices_playing,
		const float *p_side_left, const float *p_side_right, int p_to_step) {
	count_quiet(p_mono, p_side_left, p_side_right, p_frames);
	voices_last = p_voices_playing;
	if (is_changing()) {
		return process_changing(p_mono, r_left, r_right, p_frames, p_start_time, p_seconds_per_frame, p_voices_playing, p_side_left, p_side_right, p_to_step);
	}
	if (chain.is_null() || screen.bypassed) {
		return copy_dry(p_mono, r_left, r_right, p_frames, p_side_left, p_side_right);
	}
	ran = true;

	EffectChain *fx = chain.ptr();
	SynthNoteContext *ctx = context.ptr();
	// From the frame, not added up: the same in any block sizes.
	const int64_t first = std::llround(p_start_time / p_seconds_per_frame);
	for (int i = 0; i < p_frames; i++) {
		ctx->update_time((double)(first + i) * p_seconds_per_frame);
		float left = p_mono[i];
		float right = p_mono[i];
		if (p_side_left != nullptr) {
			left += p_side_left[i];
			right += p_side_right[i];
		}
		fx->process_stereo(left, right, context);
		r_left[i] = left;
		r_right[i] = right;
	}

	count_down(p_frames, p_voices_playing, p_to_step);

	// Once per block, not per sample: a source that stays NaN would otherwise
	// clear the delay lines on every sample.
	bool left_out = false;
	const int bad = screen_block(screen, fx, r_left, r_right, p_frames, p_seconds_per_frame, left_out);
	if (left_out) {
		tail_frames_left = 0;
		copy_dry(p_mono, r_left, r_right, p_frames, p_side_left, p_side_right);
	}
	return bad;
}

int SynthMasterBus::process_changing(const float *p_mono, float *r_left, float *r_right, int p_frames, double p_start_time, double p_seconds_per_frame, bool p_voices_playing,
		const float *p_side_left, const float *p_side_right, int p_to_step) {
	SynthNoteContext *ctx = context.ptr();
	// From the frame, not added up: the same in any block sizes.
	const int64_t first = std::llround(p_start_time / p_seconds_per_frame);
	int bad = 0;
	int done = 0;
	while (done < p_frames) {
		int frames = MIN(p_frames - done, SEGMENT);
		// A change that waits starts on the frame its slot is free.
		for (const Outgoing &old : outgoing) {
			if (old.kill_left > 0) {
				frames = MIN(frames, old.kill_left);
			}
		}
		EffectChain *fx = chain.is_valid() && !screen.bypassed ? chain.ptr() : nullptr;
		for (int i = 0; i < frames; i++) {
			ctx->update_time((double)(first + done + i) * p_seconds_per_frame);
			const int at = done + i;
			float in_left = p_mono[at];
			float in_right = p_mono[at];
			if (p_side_left != nullptr) {
				in_left += p_side_left[at];
				in_right += p_side_right[at];
			}
			const float dry_gain = share_at(dry, i);
			r_left[at] = in_left * dry_gain;
			r_right[at] = in_right * dry_gain;

			const float gain = share_at(share, i);
			float left = in_left * gain;
			float right = in_right * gain;
			if (fx != nullptr) {
				fx->process_stereo(left, right, context);
			}
			scratch_left[0][i] = left;
			scratch_right[0][i] = right;

			for (int k = 0; k < OUTGOING; k++) {
				Outgoing &old = outgoing[k];
				if (!old.active) {
					continue;
				}
				const float old_gain = share_at(old.share, i);
				left = in_left * old_gain;
				right = in_right * old_gain;
				old.chain->process_stereo(left, right, context);
				float out = CLAMP((float)(old.left - i) / (float)old.end_fade, 0.0f, 1.0f);
				if (old.kill_left > 0) {
					out *= (float)(old.kill_left - i) / (float)kill_total;
				}
				scratch_left[1 + k][i] = left * out;
				scratch_right[1 + k][i] = right * out;
			}
		}

		// Each chain is screened on its own, so that one cannot mute another.
		if (fx != nullptr) {
			ran = true;
			bool left_out = false;
			bad += screen_block(screen, fx, scratch_left[0], scratch_right[0], frames, p_seconds_per_frame, left_out);
			if (left_out) {
				tail_frames_left = 0;
				for (int i = 0; i < frames; i++) {
					const int at = done + i;
					const float gain = share_at(share, i);
					scratch_left[0][i] = (p_mono[at] + (p_side_left != nullptr ? p_side_left[at] : 0.0f)) * gain;
					scratch_right[0][i] = (p_mono[at] + (p_side_right != nullptr ? p_side_right[at] : 0.0f)) * gain;
				}
			}
		}
		for (int k = 0; k < OUTGOING; k++) {
			Outgoing &old = outgoing[k];
			if (!old.active) {
				continue;
			}
			bool left_out = false;
			const int old_bad = screen_block(old.screen, old.chain.ptr(), scratch_left[1 + k], scratch_right[1 + k], frames, p_seconds_per_frame, left_out);
			bad += old_bad;
			if (left_out) {
				// On its way out anyway: it is not given another chance.
				old.active = false;
				old.kill_left = has_waiting && old.kill_left > 0 ? old.kill_left : 0;
				continue;
			}
			for (int i = 0; i < frames; i++) {
				r_left[done + i] += scratch_left[1 + k][i];
				r_right[done + i] += scratch_right[1 + k][i];
			}
		}
		if (chain.is_valid()) {
			for (int i = 0; i < frames; i++) {
				r_left[done + i] += scratch_left[0][i];
				r_right[done + i] += scratch_right[0][i];
			}
		}
		bad += OutputStage::silence_non_finite(r_left + done, frames) + OutputStage::silence_non_finite(r_right + done, frames);

		// From this segment's end.
		const int to_step = p_to_step + p_frames - done - frames;
		count_down(frames, p_voices_playing, to_step);
		// A change that ends in a rest must not stop the chain it brought in
		// wherever the block happens to end.
		tail_frames_left = MAX(tail_frames_left, (int64_t)to_step);
		if (fade_total > 0) {
			fade_pos += frames;
			if (fade_pos >= fade_total) {
				settle_shares();
			}
		}
		bool room = false;
		for (Outgoing &old : outgoing) {
			old.left -= frames;
			if (old.kill_left > 0) {
				old.kill_left -= frames;
				if (old.kill_left <= 0) {
					old.kill_left = 0;
					old.active = false;
					room = true;
				}
			} else if (old.left <= 0) {
				old.active = false;
			}
		}
		if (room && has_waiting) {
			has_waiting = false;
			// `waiting` is left with a chain the bus is done with.
			start_change(waiting, waiting_tail, waiting_fade);
		}
		done += frames;
	}
	return bad;
}

} // namespace godot
