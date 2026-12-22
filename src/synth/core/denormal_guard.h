#ifndef DENORMAL_GUARD_H
#define DENORMAL_GUARD_H

#include <cstdint>

#if defined(__EMSCRIPTEN__)
// WebAssembly has no floating point control register.
#elif defined(__SSE__) || defined(_M_X64) || (defined(_M_IX86_FP) && _M_IX86_FP >= 1)
#define SYNTH_FP_MXCSR
#include <xmmintrin.h>
#elif defined(_M_ARM64)
#define SYNTH_FP_FPCR_MSVC
#include <intrin.h>
#elif defined(__aarch64__)
#define SYNTH_FP_FPCR
#elif defined(__arm__) && defined(__ARM_FP)
#define SYNTH_FP_FPSCR
#endif

namespace godot {

/**
 * @brief Turns denormals off for the current thread while it is alive.
 *
 * Sets flush-to-zero and denormals-are-zero (MXCSR on x86, the FZ bit of
 * FPCR / FPSCR on ARM) and puts the previous state back when it goes out of
 * scope, because the audio thread belongs to Godot. A no-op where there is no
 * such control (web). No allocation, safe on the audio thread.
 */
class ScopedDenormalGuard {
#if defined(SYNTH_FP_MXCSR)
	unsigned int previous;
	static constexpr unsigned int FLUSH_BITS = 0x8000u /* FTZ */ | 0x0040u /* DAZ */;
#elif defined(SYNTH_FP_FPCR_MSVC)
	int64_t previous;
	static constexpr int64_t FLUSH_BITS = 1 << 24; // FZ
	static constexpr int FPCR_REGISTER = 0x5A20; // ARM64_SYSREG(3, 3, 4, 4, 0)
#elif defined(SYNTH_FP_FPCR)
	uint64_t previous;
	static constexpr uint64_t FLUSH_BITS = 1u << 24; // FZ
#elif defined(SYNTH_FP_FPSCR)
	uint32_t previous;
	static constexpr uint32_t FLUSH_BITS = 1u << 24; // FZ
#endif

public:
	ScopedDenormalGuard() {
#if defined(SYNTH_FP_MXCSR)
		previous = _mm_getcsr();
		_mm_setcsr(previous | FLUSH_BITS);
#elif defined(SYNTH_FP_FPCR_MSVC)
		previous = _ReadStatusReg(FPCR_REGISTER);
		_WriteStatusReg(FPCR_REGISTER, previous | FLUSH_BITS);
#elif defined(SYNTH_FP_FPCR)
		__asm__ __volatile__("mrs %0, fpcr" : "=r"(previous));
		__asm__ __volatile__("msr fpcr, %0" : : "r"(previous | FLUSH_BITS));
#elif defined(SYNTH_FP_FPSCR)
		__asm__ __volatile__("vmrs %0, fpscr" : "=r"(previous));
		__asm__ __volatile__("vmsr fpscr, %0" : : "r"(previous | FLUSH_BITS));
#endif
	}

	~ScopedDenormalGuard() {
#if defined(SYNTH_FP_MXCSR)
		_mm_setcsr(previous);
#elif defined(SYNTH_FP_FPCR_MSVC)
		_WriteStatusReg(FPCR_REGISTER, previous);
#elif defined(SYNTH_FP_FPCR)
		__asm__ __volatile__("msr fpcr, %0" : : "r"(previous));
#elif defined(SYNTH_FP_FPSCR)
		__asm__ __volatile__("vmsr fpscr, %0" : : "r"(previous));
#endif
	}

	ScopedDenormalGuard(const ScopedDenormalGuard &) = delete;
	ScopedDenormalGuard &operator=(const ScopedDenormalGuard &) = delete;
};

} // namespace godot

#endif // DENORMAL_GUARD_H
