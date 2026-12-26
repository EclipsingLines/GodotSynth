#include "synth_load_limit.h"
#include <atomic>

namespace godot {

namespace {

struct Slot {
	std::atomic<bool> used{ false };
	std::atomic<bool> exempt{ false };
	std::atomic<float> load{ 0.0f };
	std::atomic<int64_t> published_at{ 0 }; // 0: never
};

std::atomic<float> limit{ 0.0f };
Slot slots[SynthLoadLimit::MAX_SLOTS];
std::atomic<int> slots_in_use{ 0 }; // Every slot ever claimed is below this

} // namespace

void SynthLoadLimit::set(float p_limit) {
	limit.store(p_limit, std::memory_order_relaxed);
}

float SynthLoadLimit::get() {
	return limit.load(std::memory_order_relaxed);
}

int SynthLoadLimit::claim_slot() {
	for (int i = 0; i < MAX_SLOTS; i++) {
		bool expected = false;
		if (slots[i].used.compare_exchange_strong(expected, true)) {
			int end = slots_in_use.load(std::memory_order_relaxed);
			while (end <= i && !slots_in_use.compare_exchange_weak(end, i + 1)) {
			}
			return i;
		}
	}
	return -1;
}

void SynthLoadLimit::release_slot(int p_slot) {
	if (p_slot >= 0) {
		slots[p_slot].published_at.store(0, std::memory_order_relaxed);
		slots[p_slot].used.store(false, std::memory_order_release);
	}
}

void SynthLoadLimit::publish(int p_slot, float p_load, bool p_exempt, int64_t p_now) {
	slots[p_slot].load.store(p_load, std::memory_order_relaxed);
	slots[p_slot].exempt.store(p_exempt, std::memory_order_relaxed);
	slots[p_slot].published_at.store(p_now, std::memory_order_relaxed);
}

SynthLoadLimit::Sum SynthLoadLimit::sum(int64_t p_now) {
	Sum result;
	const int end = slots_in_use.load(std::memory_order_relaxed);
	for (int i = 0; i < end; i++) {
		const int64_t at = slots[i].published_at.load(std::memory_order_relaxed);
		if (at == 0 || p_now - at > STALE_NSEC) {
			continue;
		}
		const double load = slots[i].load.load(std::memory_order_relaxed);
		result.total += load;
		if (slots[i].exempt.load(std::memory_order_relaxed)) {
			result.exempt += load;
		}
	}
	return result;
}

} // namespace godot
