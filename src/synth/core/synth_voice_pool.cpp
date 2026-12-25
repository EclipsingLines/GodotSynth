#include "synth_voice_pool.h"
#include "audio_stream_generator_engine.h"

namespace godot {

namespace {
std::atomic<uint64_t> next_pool_id{ 1 };
std::atomic<uint64_t> starts{ 0 };
} // namespace

SynthVoicePool::SynthVoicePool() :
		id(next_pool_id.fetch_add(1)) {}

uint64_t SynthVoicePool::next_order() {
	return starts.fetch_add(1, std::memory_order_relaxed) + 1;
}

std::shared_ptr<SynthParameterSet> SynthVoicePool::parameter_set(const String &p_name) {
	const std::lock_guard<std::mutex> lock(sets_mutex);
	for (const auto &entry : sets) {
		if (entry.first == p_name) {
			return entry.second;
		}
	}
	std::shared_ptr<SynthParameterSet> set = std::make_shared<SynthParameterSet>();
	set->pool = id;
	if (!resolve_on_voices(p_name, set->parameters)) {
		return nullptr;
	}
	const String parameter_name = p_name.trim_suffix(".note");
	set->geometric = parameter_name.get_slice(".", parameter_name.get_slice_count(".") - 1) == "cutoff";
	sets.emplace_back(p_name, set);
	return set;
}

bool SynthVoicePool::resolve_on_voices(const String &p_name, std::vector<SynthTarget> &r_targets) const {
	bool found = false;
	for (const Ref<SynthVoice> &voice : voices) {
		const SynthTarget target = voice->resolve_target(p_name);
		found = found || target.is_valid();
		r_targets.push_back(target);
	}
	return found;
}

String SynthVoicePool::describe_unknown(const String &p_name) const {
	for (const Ref<SynthVoice> &voice : voices) {
		if (voice->get_engine().is_valid()) {
			return voice->get_engine()->describe_unknown(p_name);
		}
	}
	return "no parameter '" + p_name + "'";
}

int SynthVoicePool::resolve_control(const String &p_name) {
	for (int i = 0; i < control_count; i++) {
		if (control_names[i] == p_name) {
			return i;
		}
	}
	if (control_count >= MAX_CONTROLS || voices.empty()) {
		return -1;
	}

	std::vector<SynthTarget> parameters;
	if (!resolve_on_voices(p_name, parameters)) {
		return -1;
	}
	control_names[control_count] = p_name;
	controls[control_count] = std::move(parameters);
	return control_count++;
}

const SynthTarget *SynthVoicePool::get_note_parameter(int p_slot, const SynthNoteContext *p_context) const {
	if (p_slot < 0 || p_slot >= MAX_CONTROLS || p_context == nullptr) {
		return nullptr;
	}
	for (size_t i = 0; i < voices.size(); i++) {
		if (voices[i]->plays(p_context) && i < controls[p_slot].size()) {
			return controls[p_slot][i].is_valid() ? &controls[p_slot][i] : nullptr;
		}
	}
	return nullptr;
}

const Ref<SynthVoice> *SynthVoicePool::choose(bool &r_stolen, bool p_full, bool &r_limited) {
	r_stolen = false;
	r_limited = false;
	const int count = (int)voices.size();

	// Under a limit only the sounding voices can be taken, a bit for each of the
	// pool's 32 at most. Read once: note_on() on the main thread changes the answer.
	uint64_t sounding = 0;
	// A synth keeps one voice: a pool with none sounding takes a free one.
	if (p_full) {
		int active = 0;
		for (int i = 0; i < count && i < 64; i++) {
			const bool is_active = voices[i]->is_active();
			active += is_active ? 1 : 0;
			sounding |= is_active && !voices[i]->is_waiting() ? uint64_t(1) << i : 0;
		}
		p_full = sounding != 0;
		r_limited = p_full && active < count;
	}

	// A free voice. Going round keeps a voice out of use for as long as possible.
	for (int n = 0; n < count && !p_full; n++) {
		const int i = (next_voice + n) % count;
		if (!voices[i]->is_active()) {
			next_voice = (i + 1) % count;
			voices[i]->set_order(next_order());
			return &voices[i];
		}
	}

	// A voice that only rings out its effects loses no note: the new note plays
	// into the same effects, so the echoes stay.
	int ringing = -1;
	int released = -1;
	int held = -1;
	int oldest = -1;
	for (int i = 0; i < count; i++) {
		const SynthVoice *voice = voices[i].ptr();
		if (p_full && !(sounding >> i & 1)) {
			continue;
		}
		const int32_t rung = voice->get_rung_frames();
		if (rung >= 0) {
			if (ringing < 0 || rung > voices[ringing]->get_rung_frames() || (rung == voices[ringing]->get_rung_frames() && voice->get_order() < voices[ringing]->get_order())) {
				ringing = i;
			}
			continue;
		}
		if (oldest < 0 || voice->get_order() < voices[oldest]->get_order()) {
			oldest = i;
		}
		if (voice->is_released()) {
			if (released < 0 || voice->get_level() < voices[released]->get_level() || (voice->get_level() == voices[released]->get_level() && voice->get_order() < voices[released]->get_order())) {
				released = i;
			}
		} else if (held < 0 || voice->get_order() < voices[held]->get_order()) {
			held = i;
		}
	}

	int chosen = ringing;
	if (chosen < 0) {
		const int current = policy.load(std::memory_order_relaxed);
		if (current == STEAL_DROP_NEW || count == 0) {
			return nullptr;
		}
		chosen = current == STEAL_OLDEST ? oldest : (released >= 0 ? released : held);
		r_stolen = true;
	}
	if (chosen < 0) {
		return nullptr; // Not reachable, and never an index that was not found
	}
	voices[chosen]->set_order(next_order());
	return &voices[chosen];
}

} // namespace godot
