#include "effect_chain.h"
#include "../core/output_stage.h"
#include "../core/synth_note_context.h"
#include "synth_audio_effect.h"
#include <algorithm>
#include <cstring>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {

void EffectChain::_bind_methods() {
	ClassDB::bind_method(D_METHOD("process_sample", "sample", "context"), &EffectChain::process_sample);
	ClassDB::bind_method(D_METHOD("reset"), &EffectChain::reset);
	ClassDB::bind_method(D_METHOD("set_effects", "effects"), &EffectChain::set_effects);
	ClassDB::bind_method(D_METHOD("get_effects"), &EffectChain::get_effects);
	ClassDB::bind_method(D_METHOD("add_effect", "effect"), &EffectChain::add_effect);
	ClassDB::bind_method(D_METHOD("get_max_tail_length"), &EffectChain::get_max_tail_length);
	ClassDB::bind_method(D_METHOD("set_sample_rate", "sample_rate"), &EffectChain::set_sample_rate);
	ClassDB::bind_method(D_METHOD("get_sample_rate"), &EffectChain::get_sample_rate);

	ADD_PROPERTY(PropertyInfo(Variant::ARRAY, "effects", PROPERTY_HINT_TYPE_STRING, String::num(Variant::OBJECT) + "/" + String::num(PROPERTY_HINT_RESOURCE_TYPE) + ":SynthAudioEffect"),
			"set_effects", "get_effects");
}

EffectChain::EffectChain() {
}

EffectChain::~EffectChain() {
}

void EffectChain::rebuild_effect_ptrs() {
	effect_ptrs.clear();
	effect_places.clear();
	for (int i = 0; i < effects.size(); i++) {
		Ref<SynthAudioEffect> effect = effects[i];
		if (effect.is_valid() && effect->is_enabled()) {
			effect_ptrs.push_back(effect.ptr());
			effect_places.push_back(i);
			// Looks the names up here, so that the audio thread need not.
			effect->can_mute_output();
		}
	}
	stage_peaks.assign(effect_ptrs.size() + 1, 0u);
	stage_highs.assign(effect_ptrs.size() + 1, 0u);
	// The right-channel copies follow effect_ptrs; redo them if they existed.
	if (stereo_prepared) {
		prepare_stereo();
	}
}

void EffectChain::set_effects(const TypedArray<SynthAudioEffect> &p_effects) {
	effects = p_effects;
	rebuild_effect_ptrs();
}

void EffectChain::set_sample_rate(float p_sample_rate) {
	if (p_sample_rate <= 0.0f) {
		return;
	}
	sample_rate = p_sample_rate;
	for (int i = 0; i < effects.size(); i++) {
		Ref<SynthAudioEffect> effect = effects[i];
		if (effect.is_valid()) {
			effect->set_sample_rate(sample_rate);
		}
	}
	rebuild_effect_ptrs();
}

void EffectChain::set_tempo(double p_bpm) {
	for (SynthAudioEffect *effect : effect_ptrs) {
		effect->set_tempo(p_bpm);
	}
	for (Ref<SynthAudioEffect> &copy : right_copies) {
		if (copy.is_valid()) {
			copy->set_tempo(p_bpm);
		}
	}
}

float EffectChain::get_sample_rate() const {
	return sample_rate;
}

TypedArray<SynthAudioEffect> EffectChain::get_effects() const {
	return effects;
}

void EffectChain::add_effect(const Ref<SynthAudioEffect> &effect) {
	if (effect.is_valid()) {
		effects.push_back(effect);
		rebuild_effect_ptrs();
	}
}

float EffectChain::get_max_tail_length() const {
	// Called from the audio thread (voice tail checks): no Variant access.
	float max_tail_length = 0.0f;
	for (SynthAudioEffect *effect : effect_ptrs) {
		max_tail_length = MAX(max_tail_length, effect->get_tail_length());
	}
	return max_tail_length;
}

float EffectChain::get_tail_length() const {
	float tail_length = 0.0f;
	for (SynthAudioEffect *effect : effect_ptrs) {
		tail_length += MAX(0.0f, effect->get_tail_length());
	}
	return tail_length;
}

float EffectChain::get_echo_sum(bool &r_muting) const {
	float gap = 0.0f;
	r_muting = false;
	for (SynthAudioEffect *effect : effect_ptrs) {
		gap += MAX(0.0f, effect->get_echo_gap());
		r_muting = r_muting || effect->can_mute_output();
	}
	return gap;
}

float EffectChain::get_echo_gap() const {
	bool muting = false;
	const float gap = get_echo_sum(muting);
	// An echo that comes out while a level is closed is not heard, and the next
	// one may be: silence says nothing until the tails are over.
	return muting ? MAX(gap, get_tail_length()) : gap;
}

Ref<EffectChain> EffectChain::duplicate() const {
	Ref<EffectChain> new_chain = memnew(EffectChain);

	// Create new instances of each effect
	for (int i = 0; i < effects.size(); i++) {
		Ref<SynthAudioEffect> effect = effects[i];
		if (effect.is_valid()) {
			Ref<SynthAudioEffect> new_effect = effect->duplicate();
			if (new_effect.is_valid()) {
				// Here for every class, so that no duplicate() has to.
				new_effect->set_enabled(effect->is_enabled());
				new_chain->add_effect(new_effect);
			}
		}
	}

	new_chain->set_sample_rate(sample_rate);
	return new_chain;
}

namespace {

inline void record_peak(uint32_t &r_peak, float p_x) {
	const uint32_t magnitude = OutputStage::magnitude_bits(p_x);
	r_peak = magnitude > r_peak ? magnitude : r_peak;
}

} // namespace

float EffectChain::process_sample(const float &sample, const Ref<SynthNoteContext> &context) {
	const size_t count = effect_ptrs.size();
	if (count == 0) {
		return sample;
	}
	float processed_sample = sample;
	if (input_altered) {
		float unused = 0.0f;
		if (!alter_input(processed_sample, unused)) {
			return processed_sample;
		}
	}
	uint32_t *peaks = stage_peaks.data();
	record_peak(peaks[0], processed_sample);
	for (size_t i = 0; i < count; i++) {
		processed_sample = effect_ptrs[i]->process_sample(processed_sample, context);
		record_peak(peaks[i + 1], processed_sample);
	}
	return processed_sample;
}

EffectChain::Levels EffectChain::take_levels() {
	const uint32_t limit = OutputStage::magnitude_bits(OutputStage::RUNAWAY_LIMIT);
	const uint32_t infinity = 0x7f800000u;
	Levels levels;
	// The largest peak that has gone into the effect, at least full scale.
	float before = 1.0f;
	for (size_t i = 0; i < stage_peaks.size(); i++) {
		const uint32_t bits = stage_peaks[i];
		stage_peaks[i] = 0;
		levels.processed = levels.processed || bits != 0;
		if (bits >= infinity) {
			levels.non_finite = true;
			continue;
		}
		float peak;
		std::memcpy(&peak, &bits, sizeof(peak));
		stage_highs[i] = bits > stage_highs[i] ? bits : stage_highs[i];
		float high;
		std::memcpy(&high, &stage_highs[i], sizeof(high));
		// The input (index 0) is not an effect's doing.
		if (i > 0) {
			levels.runaway = levels.runaway || bits > limit;
			levels.steep = levels.steep || peak > OutputStage::STEEP_GAIN * before;
		}
		before = MAX(high, 1.0f);
	}
	return levels;
}

void EffectChain::clear_stage_peaks() {
	std::fill(stage_peaks.begin(), stage_peaks.end(), 0u);
	std::fill(stage_highs.begin(), stage_highs.end(), 0u);
}

void EffectChain::prepare_stereo() {
	stereo_prepared = true;
	right_copies.clear();
	right_copies.resize(effect_ptrs.size());
	for (size_t i = 0; i < effect_ptrs.size(); i++) {
		SynthAudioEffect *effect = effect_ptrs[i];
		if (!effect->is_stereo()) {
			Ref<SynthAudioEffect> copy = effect->duplicate();
			if (copy.is_valid()) {
				copy->set_sample_rate(sample_rate);
				copy->reset();
			}
			right_copies[i] = copy;
		}
	}
}

Ref<SynthAudioEffect> EffectChain::get_right_copy(int p_index) const {
	for (size_t i = 0; i < effect_places.size() && i < right_copies.size(); i++) {
		if (effect_places[i] == p_index) {
			return right_copies[i];
		}
	}
	return Ref<SynthAudioEffect>();
}

void EffectChain::process_stereo(float &left, float &right, const Ref<SynthNoteContext> &context) {
	if (effect_ptrs.empty()) {
		return;
	}
	if (input_altered && !alter_input(left, right)) {
		return;
	}
	uint32_t *peaks = stage_peaks.data();
	record_peak(peaks[0], left);
	record_peak(peaks[0], right);
	for (size_t i = 0; i < effect_ptrs.size(); i++) {
		SynthAudioEffect *effect = effect_ptrs[i];
		if (effect->is_stereo()) {
			effect->process_stereo(left, right, context);
		} else {
			left = effect->process_sample(left, context);
			if (i < right_copies.size() && right_copies[i].is_valid()) {
				right = right_copies[i]->process_sample(right, context);
			} else {
				// No copy (the effect can't duplicate itself): use the left result.
				right = left;
			}
		}
		record_peak(peaks[i + 1], left);
		record_peak(peaks[i + 1], right);
	}
}

void EffectChain::note_start() {
	for (SynthAudioEffect *effect : effect_ptrs) {
		effect->note_start();
	}
	for (Ref<SynthAudioEffect> &copy : right_copies) {
		if (copy.is_valid()) {
			copy->note_start();
		}
	}
}

void EffectChain::note_takeover() {
	for (SynthAudioEffect *effect : effect_ptrs) {
		effect->note_takeover();
	}
	for (Ref<SynthAudioEffect> &copy : right_copies) {
		if (copy.is_valid()) {
			copy->note_takeover();
		}
	}
}

void EffectChain::reset() {
	for (int i = 0; i < effects.size(); i++) {
		Ref<SynthAudioEffect> effect = effects[i];
		if (effect.is_valid()) {
			effect->reset();
		}
	}
	for (Ref<SynthAudioEffect> &copy : right_copies) {
		if (copy.is_valid()) {
			copy->reset();
		}
	}
	clear_stage_peaks();
}

void EffectChain::reset_for_seed() {
	// Not while a choked hit is still fading through the effects: that would click.
	if (has_input_tail()) {
		return;
	}
	for (SynthAudioEffect *effect : effect_ptrs) {
		effect->reset_for_seed();
	}
	for (Ref<SynthAudioEffect> &copy : right_copies) {
		if (copy.is_valid()) {
			copy->reset_for_seed();
		}
	}
	clear_stage_peaks();
}

void EffectChain::reserve_input_tail(int p_samples) {
	if ((int)tail_left.size() < p_samples) {
		tail_left.resize(p_samples, 0.0f);
		tail_right.resize(p_samples, 0.0f);
	}
}

void EffectChain::add_input_tail(const float *p_left, const float *p_right, int p_samples) {
	// What is still waiting moves to the front.
	const int waiting = tail_end - tail_at;
	for (int i = 0; i < (int)tail_left.size(); i++) {
		tail_left[i] = i < waiting ? tail_left[tail_at + i] : 0.0f;
		tail_right[i] = i < waiting ? tail_right[tail_at + i] : 0.0f;
	}
	const int count = MIN(p_samples, (int)tail_left.size());
	for (int i = 0; i < count; i++) {
		tail_left[i] += p_left[i];
		tail_right[i] += p_right[i];
	}
	tail_at = 0;
	tail_end = MAX(waiting, count);
	update_input_altered();
}

void EffectChain::reset_realtime() {
	tail_at = tail_end = 0;
	update_input_altered();
	for (SynthAudioEffect *effect : effect_ptrs) {
		effect->reset();
	}
	for (Ref<SynthAudioEffect> &copy : right_copies) {
		if (copy.is_valid()) {
			copy->reset();
		}
	}
	clear_stage_peaks();
}

} // namespace godot
