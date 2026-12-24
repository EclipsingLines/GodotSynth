#ifndef SYNTH_MACROS_H
#define SYNTH_MACROS_H

#include <atomic>
#include <cstdint>
#include <godot_cpp/classes/resource.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/string.hpp>
#include <memory>

namespace godot {

class AudioStreamGeneratorEngine;
class EffectChain;
class SynthConfiguration;

// One entry of SynthConfiguration.macros: a named value from 0 to 1 that the game sets.
class SynthMacro : public Resource {
	GDCLASS(SynthMacro, Resource)

private:
	String name;
	float default_value = 0.0f;
	float smoothing_ms = 20.0f;

protected:
	static void _bind_methods();

public:
	static constexpr float DEFAULT_SMOOTHING_MS = 20.0f;
	static constexpr float MAX_SMOOTHING_MS = 10000.0f;

	// Not set_name(): that is Resource's, for resource_name.
	void set_macro_name(const String &p_name);
	String get_macro_name() const { return name; }
	void set_default_value(float p_value);
	float get_default_value() const { return default_value; }
	void set_smoothing_ms(float p_ms);
	float get_smoothing_ms() const { return smoothing_ms; }
};

/**
 * @brief The macro values of one player, or of one track of the offline mixer.
 *
 * Plain C++, shared (std::shared_ptr) by the player, its playback and the macro
 * sources of its voices and master chain. It lives as long as its player: a
 * name keeps its slot, so a value stays when the configuration changes.
 * Slots are only added, on the main thread, before anything can read them.
 *
 * A change glides to its target in a straight line. The value moves on a grid
 * of GRID frames of the playback's clock and reaches the target exactly, so it
 * depends on the changes alone, not on how the mix is cut into blocks.
 * Nothing here allocates, locks or frees on the audio thread.
 */
class SynthMacroBlock {
public:
	static constexpr int CAPACITY = 64; // Names over a player's life
	static constexpr int MAX_DECLARED = 16; // Per configuration
	static constexpr int GRID = 16;

	// Main thread: the slot of p_name, or -1.
	int find(const String &p_name) const;
	// Main thread: the slot of p_name, made with p_value if need be; -1 when full.
	int add(const String &p_name, float p_value);
	// Main thread: takes the configuration's macros and the names its sources
	// use. A new default is applied unless the game has set the macro.
	void declare(const Ref<SynthConfiguration> &p_config);
	// Main thread: the names of the configuration last declared.
	const PackedStringArray &get_names() const { return names_in_use; }

	// Main thread: a change that is applied at the start of the next mix.
	void set(int p_slot, float p_value);
	// Any thread: what the value of the slot is on its way to.
	float get_target(int p_slot) const { return slots[p_slot].published.load(std::memory_order_relaxed); }
	// Any thread: the value as sources read it.
	float get_value(int p_slot) const { return slots[p_slot].value.load(std::memory_order_relaxed); }
	// Main thread: true the first time it is asked for a slot.
	bool warn_once(int p_slot);

	// Audio thread (or while it is not mixing).
	bool is_empty() const { return count.load(std::memory_order_acquire) == 0; }
	// Takes in the changes made with set(), as of p_frame.
	void take_changes(int64_t p_frame, float p_sample_rate);
	// Heads for p_value from p_frame on, over the macro's smoothing time or
	// over p_frames if that is longer. With p_frames > 0 it is a ramp that was
	// asked for, which runs its length also while nothing sounds.
	void set_target(int p_slot, float p_value, int64_t p_frame, int64_t p_frames, float p_sample_rate);
	enum Change {
		STILL,
		MOVING,
		ARRIVED, ///< A value reached its target.
	};
	// Writes the values for the block that starts at p_position. With p_jump
	// nothing is sounding: every glide that is not a ramp is at its target at once.
	Change update(int64_t p_position, bool p_jump);
	// The most frames that can be mixed from p_position before a value changes.
	int64_t frames_until_change(int64_t p_position) const;
	// Every value arrives: the clock the glides were counted on ends here.
	void finish_all();
	// A scheduled change reached the slot: a new default leaves it alone.
	void keep_value(int p_slot) {
		if (p_slot >= 0 && p_slot < count.load(std::memory_order_acquire)) {
			slots[p_slot].set_by_game.store(true, std::memory_order_relaxed);
		}
	}

private:
	struct Slot {
		// Main thread
		String name;
		float declared_default = 0.0f;
		bool warned = false;
		// Both threads
		std::atomic<bool> set_by_game{ false };
		std::atomic<float> pending{ 0.0f };
		std::atomic<bool> has_pending{ false };
		std::atomic<float> published{ 0.0f };
		std::atomic<float> value{ 0.0f };
		std::atomic<float> smoothing_ms{ SynthMacro::DEFAULT_SMOOTHING_MS };
		// Audio thread
		float from = 0.0f;
		float to = 0.0f;
		int64_t start = 0;
		int64_t length = 0; // 0: at rest
		bool ramp = false; // Asked for with a length of its own
	};

	Slot slots[CAPACITY];
	std::atomic<int> count{ 0 };
	std::atomic<bool> any_pending{ false };
	int moving = 0; // Audio thread: slots with a length
	PackedStringArray names_in_use; // Main thread

	static float value_at(const Slot &p_slot, int64_t p_frame);
};

// Main thread: a block of its own with the configuration's defaults, for a render
// that nothing sets a macro in.
std::shared_ptr<SynthMacroBlock> synth_default_macros(const Ref<SynthConfiguration> &p_config);

// Main thread: connects every SynthMacroModSource of the engine, its voice
// effects, or a chain (with its right channel copies) to p_block. Only for
// copies made for this player: the binding is kept in the source.
void synth_bind_macros(const Ref<AudioStreamGeneratorEngine> &p_engine, const std::shared_ptr<SynthMacroBlock> &p_block);
void synth_bind_macros(const Ref<EffectChain> &p_chain, const std::shared_ptr<SynthMacroBlock> &p_block);

// "macro.<name>": returns true and fills r_name.
inline bool synth_parse_macro_name(const String &p_name, String &r_name) {
	if (!p_name.begins_with("macro.")) {
		return false;
	}
	r_name = p_name.substr(6);
	return true;
}

} // namespace godot

#endif // SYNTH_MACROS_H
