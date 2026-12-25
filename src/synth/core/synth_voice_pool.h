#ifndef SYNTH_VOICE_POOL_H
#define SYNTH_VOICE_POOL_H

#include "synth_note_context.h"
#include "synth_parameter_ramps.h"
#include "synth_voice.h"
#include <atomic>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/string.hpp>
#include <memory>
#include <mutex>
#include <utility>
#include <vector>

namespace godot {

/**
 * @brief The voices notes are played on, and the choice of one for a new note.
 *
 * Built on the main thread and handed to the audio thread by the note events that
 * refer to it. AudioSynthPlayer and SynthOfflineMixer both use it, so the same
 * schedule gets the same voices in both.
 *
 * The voice is chosen when the note starts (choose(), audio thread): a free one;
 * else one that only rings out its effects, the longest first; else, depending on
 * the steal policy, one that is taken from its note.
 */
class SynthVoicePool : public RefCounted {
	GDCLASS(SynthVoicePool, RefCounted)

public:
	enum StealPolicy {
		STEAL_QUIETEST, ///< A released note, the quietest first; else the oldest held one.
		STEAL_OLDEST, ///< The note that started longest ago, held or released.
		STEAL_DROP_NEW, ///< No note is cut off: the new one is not played.
	};

	// Distinct control names that notes of one pool can carry.
	static constexpr int MAX_CONTROLS = 128;

	// Mono and legato, and glide in any mode. Filled and read by the audio
	// thread (SynthAudioStreamPlayback), which never holds the last reference to
	// a context: the playback keeps one until the main thread collects it.
	struct MonoState {
		static constexpr int HELD_NOTES = 16; // Under the sounding one; the oldest is dropped
		static constexpr int WAITING_NOTES = 32; // Started, note_on() not yet seen
		static constexpr int WAITING_CONTROLS = 4 * WAITING_NOTES;

		struct Waiting {
			Ref<SynthNoteContext> context;
			int voice = -1; // The voice already given (POLY), -1 in mono and legato
		};
		struct Control {
			const SynthNoteContext *context = nullptr;
			int slot = 0;
			float value = 0.0f;
		};

		Ref<SynthNoteContext> held[HELD_NOTES]; // Oldest first
		Waiting waiting[WAITING_NOTES]; // In order of start
		Control controls[WAITING_CONTROLS];
		Ref<SynthNoteContext> sounding; // The last note played, on voices[voice]
		int held_count = 0;
		int waiting_count = 0;
		int control_count = 0;
		int voice = 0;
		float last_note = 0.0f;
		bool has_last = false;

		bool is_idle() const { return held_count == 0 && waiting_count == 0; }
		bool is_waiting(const SynthNoteContext *p_context) const {
			for (int i = 0; i < waiting_count; i++) {
				if (waiting[i].context.ptr() == p_context && waiting[i].voice < 0) {
					return true;
				}
			}
			return false;
		}
	};
	MonoState mono;

private:
	// Set on the main thread, read on the audio thread (see set_voice_settings()).
	std::atomic<int> voice_mode{ 0 };
	std::atomic<float> glide_time{ 0.0f };
	std::atomic<bool> glide_always{ false };
	std::vector<Ref<SynthVoice>> voices;
	std::atomic<int> policy{ STEAL_QUIETEST };
	// Audio thread.
	int next_voice = 0; // Where the search for a free voice goes on

	// Per control name, the parameter of each voice. An entry is written once, on
	// the main thread, before the first event that uses it is queued, and never
	// again: the audio thread reads it without a lock.
	String control_names[MAX_CONTROLS];
	std::vector<SynthTarget> controls[MAX_CONTROLS];
	int control_count = 0; // Main thread

	// The parameter sets asked for so far, by name. Locked: set_parameter() may be
	// called from any thread but the audio thread, which never comes here.
	std::mutex sets_mutex;
	std::vector<std::pair<String, std::shared_ptr<SynthParameterSet>>> sets;
	const uint64_t id; // Unique, never 0

protected:
	static void _bind_methods() {}

	// p_name on each voice; false when no voice has it.
	bool resolve_on_voices(const String &p_name, std::vector<SynthTarget> &r_targets) const;

public:
	SynthVoicePool();
	uint64_t get_id() const { return id; }
	// The next number in the order of starts (SynthVoice::get_order()), one count
	// for all pools.
	static uint64_t next_order();

	// Main thread: the parameter p_name of every voice, or null when no voice has it.
	std::shared_ptr<SynthParameterSet> parameter_set(const String &p_name);

	// Main thread, before the pool is used.
	void add_voice(const Ref<SynthVoice> &p_voice) {
		p_voice->pool_id = id;
		voices.push_back(p_voice);
	}

	int get_voice_count() const { return (int)voices.size(); }
	const Ref<SynthVoice> &get_voice(int p_index) const { return voices[p_index]; }

	void set_steal_policy(int p_policy) { policy.store(p_policy, std::memory_order_relaxed); }
	bool is_dropping_new() const { return policy.load(std::memory_order_relaxed) == STEAL_DROP_NEW; }
	bool has_free_voice() const {
		for (const Ref<SynthVoice> &voice : voices) {
			if (!voice->is_active()) {
				return true;
			}
		}
		return false;
	}

	// The values of SynthConfiguration's voice_mode, glide_time and glide_mode.
	void set_voice_settings(int p_mode, float p_glide_time, int p_glide_mode) {
		voice_mode.store(p_mode, std::memory_order_relaxed);
		glide_time.store(p_glide_time, std::memory_order_relaxed);
		glide_always.store(p_glide_mode != 0, std::memory_order_relaxed);
	}
	int get_voice_mode() const { return voice_mode.load(std::memory_order_relaxed); }
	float get_glide_time() const { return glide_time.load(std::memory_order_relaxed); }
	bool get_glide_always() const { return glide_always.load(std::memory_order_relaxed); }

	// Main thread: the slot of the control p_name for note events, or -1 when no
	// voice has such a parameter (or MAX_CONTROLS names are in use).
	int resolve_control(const String &p_name);

	// Main thread: what to tell about a name no voice has.
	String describe_unknown(const String &p_name) const;

	// Audio thread: the parameter in slot p_slot of the voice that plays
	// p_context, null if no voice of the pool does.
	const SynthTarget *get_note_parameter(int p_slot, const SynthNoteContext *p_context) const;

	// Audio thread: the voice for a note that starts now, null to drop the note.
	// r_stolen says that the voice still plays a note, which is cut off. Looks at
	// each voice once and allocates nothing. p_full: the load limit allows no more
	// voices, so one that sounds is taken. r_limited: a free one was left for that.
	const Ref<SynthVoice> *choose(bool &r_stolen, bool p_full, bool &r_limited);
};

} // namespace godot

#endif // SYNTH_VOICE_POOL_H
