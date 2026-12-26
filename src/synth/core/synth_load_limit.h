#ifndef SYNTH_LOAD_LIMIT_H
#define SYNTH_LOAD_LIMIT_H

// The load limit (SynthStats.set_load_limit()): what the playbacks of the process
// share, and the control loop each one runs on its own voices.
//
// Threads: the limit is written by any thread and read by the rendering one. A
// slot is claimed and released where its playback is created and freed, and
// written by the thread that renders that playback. Everything shared is atomic.

#include <cmath>
#include <cstdint>

namespace godot {

class SynthLoadLimit {
public:
	static constexpr int MAX_SLOTS = 256; // Playbacks beyond these are not limited
	// A playback that has not rendered for this long (stopped, paused) is out of
	// the sum. Longer than any driver waits between its callbacks.
	static constexpr int64_t STALE_NSEC = 200000000;

	struct Sum {
		double total = 0.0;
		double exempt = 0.0; // Of the total: playbacks that shed nothing
	};

	static void set(float p_limit);
	static float get();
	static int claim_slot(); // -1: none left
	static void release_slot(int p_slot);
	static void publish(int p_slot, float p_load, bool p_exempt, int64_t p_now);
	static Sum sum(int64_t p_now);
};

// The load of one playback as the limit sees it: much quicker than the meter's,
// and one late block (the system interrupted the thread) counts for little.
class SynthLoadEstimate {
public:
	static constexpr double SMOOTH_SECONDS = 0.05;
	static constexpr double CAP = 1.5; // Of the limit: the most one block counts as

	double add(double p_block_load, double p_seconds, double p_limit) {
		const double block_load = std::fmin(p_block_load, CAP * p_limit);
		load += (1.0 - std::exp(-p_seconds / SMOOTH_SECONDS)) * (block_load - load);
		return load;
	}
	void reset() { load = 0.0; }

private:
	double load = 0.0;
};

// How many voices one playback may sound. All times are audio time.
class SynthLoadLimiter {
public:
	static constexpr int UNLIMITED = 1 << 30;
	static constexpr double ACT_SECONDS = 0.05; // Over the limit this long before a step
	static constexpr double SETTLE_SECONDS = 0.15; // Between steps: the estimate has followed
	static constexpr double MIN_STEP_VOICES = 0.25; // Or a load just over never gets a voice
	static constexpr double ROOM = 0.75; // Voices come back below this share of the limit
	static constexpr double RECOVER_SECONDS = 0.5; // Up to twice this, by the phase
	static constexpr double MAX_RECOVER_SECONDS = 16.0;
	static constexpr double FAILED_SECONDS = 1.5; // Shed this soon after giving back: it did not fit

	// p_phase (0 to 1): keeps playbacks from all rounding and returning alike.
	void reset(double p_phase = 0.5) {
		ceiling = UNLIMITED;
		phase = p_phase;
		debt = p_phase;
		over_for = under_for = 0.0;
		since_step = since_raise = MAX_RECOVER_SECONDS;
		wait = base_wait();
		raised_from = failed_at = 0.0;
	}
	int get_ceiling() const { return ceiling; }

	// p_total and p_exempt: SynthLoadLimit::Sum. p_sounding: the voices of this
	// playback; p_full: its polyphony. p_exempted: it sheds nothing.
	int update(double p_total, double p_exempt, double p_limit, int p_sounding, int p_full, bool p_exempted, double p_seconds) {
		if (p_exempted) {
			ceiling = UNLIMITED;
			return ceiling;
		}
		since_step += p_seconds;
		since_raise += p_seconds;
		if (p_total > p_limit) {
			under_for = 0.0;
			over_for += p_seconds;
			if (over_for < ACT_SECONDS || since_step < SETTLE_SECONDS || p_sounding <= 1 || !(p_total > p_exempt)) {
				return ceiling;
			}
			// The share of the voices that would bring the total to the limit, if
			// the load went with the voices.
			const double share = std::fmin(1.0, (p_total - p_limit) / (p_total - p_exempt));
			debt += std::fmax(p_sounding * share, MIN_STEP_VOICES);
			int drop = (int)debt;
			debt -= drop;
			since_step = 0.0; // Also when the share is not yet a voice
			// Never more than half at once, and never the last voice.
			const int most = p_sounding / 2;
			drop = drop < most ? drop : most;
			if (drop > 0) {
				if (since_raise < FAILED_SECONDS) {
					wait = std::fmin(wait * 2.0, MAX_RECOVER_SECONDS);
					failed_at = raised_from;
				} else {
					wait = base_wait();
					failed_at = 0.0;
				}
				ceiling = (ceiling < p_sounding ? ceiling : p_sounding) - drop;
				ceiling = ceiling > 1 ? ceiling : 1;
				since_raise = MAX_RECOVER_SECONDS;
			}
			return ceiling;
		}
		over_for = 0.0;
		if (ceiling == UNLIMITED || !(p_total < ROOM * p_limit)) {
			under_for = 0.0;
			return ceiling;
		}
		under_for += p_seconds;
		// Something else got cheaper since a voice did not fit: no need to wait long.
		const double needed = p_total < 0.6 * failed_at ? base_wait() : wait;
		if (under_for >= needed && since_step >= needed) {
			raised_from = p_total;
			ceiling += ceiling / 4 > 1 ? ceiling / 4 : 1;
			under_for = 0.0;
			since_raise = 0.0;
			if (ceiling >= p_full) {
				ceiling = UNLIMITED;
			}
		}
		return ceiling;
	}

private:
	double base_wait() const { return RECOVER_SECONDS * (1.0 + phase); }

	int ceiling = UNLIMITED;
	double phase = 0.5;
	double debt = 0.5; // Fraction of a voice still to be shed
	double over_for = 0.0;
	double under_for = 0.0;
	double since_step = MAX_RECOVER_SECONDS;
	double since_raise = MAX_RECOVER_SECONDS;
	double wait = RECOVER_SECONDS * 1.5;
	double raised_from = 0.0; // The total when voices were last given back
	double failed_at = 0.0; // That of the last time they did not fit, 0: none
};

// The phase of the playback in slot p_slot.
inline double synth_load_phase(int p_slot) {
	return std::fmod(0.5 + 0.6180339887 * p_slot, 1.0);
}

} // namespace godot

#endif // SYNTH_LOAD_LIMIT_H
