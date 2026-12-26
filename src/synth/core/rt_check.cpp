#include "rt_check.h"

#ifdef SYNTH_RT_CHECK

#include <dlfcn.h>
#include <stdlib.h>
#include <atomic>

namespace godot {

namespace {
using Mark = void (*)();
// Looked up when the library is loaded, not in the mix. Null without the watcher.
const Mark enter_mark = reinterpret_cast<Mark>(dlsym(RTLD_DEFAULT, "synth_rt_enter"));
const Mark leave_mark = reinterpret_cast<Mark>(dlsym(RTLD_DEFAULT, "synth_rt_leave"));
// The proof that the check works: with this variable set, the first mix allocates once.
std::atomic<bool> selftest{ getenv("SYNTH_RT_SELFTEST") != nullptr };
} // namespace

__attribute__((noinline)) static void synth_rt_selftest_violation() {
	void *volatile block = malloc(64); // Volatile: or the pair is optimized away
	free(block);
	block = nullptr; // And free() no tail call: the report looks for this function
}

ScopedRealtime::ScopedRealtime() {
	if (enter_mark != nullptr) {
		enter_mark();
		if (selftest.load(std::memory_order_relaxed) && selftest.exchange(false)) {
			synth_rt_selftest_violation();
		}
	}
}

ScopedRealtime::~ScopedRealtime() {
	if (leave_mark != nullptr) {
		leave_mark();
	}
}

} // namespace godot

#endif // SYNTH_RT_CHECK
