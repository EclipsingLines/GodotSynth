#ifndef SYNTH_RT_CHECK_H
#define SYNTH_RT_CHECK_H

namespace godot {

/**
 * @brief Marks code that the audio thread runs, for tools/rt_check.sh.
 *
 * One at the top of every entry of the audio thread into the extension. While it
 * lives, the preloaded watcher (tests/rt_check/rt_watch.c) reports every
 * allocation, free, lock, sleep and file access of the thread. In a normal build
 * (without SCons' rt_check=yes) it is empty.
 */
struct ScopedRealtime {
#ifdef SYNTH_RT_CHECK
	ScopedRealtime();
	~ScopedRealtime();
#else
	ScopedRealtime() {}
#endif
	ScopedRealtime(const ScopedRealtime &) = delete;
	ScopedRealtime &operator=(const ScopedRealtime &) = delete;
};

} // namespace godot

#endif // SYNTH_RT_CHECK_H
