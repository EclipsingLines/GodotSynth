#ifndef SYNTH_STATS_H
#define SYNTH_STATS_H

#include <godot_cpp/classes/object.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/vector2.hpp>

namespace godot {

// What all the synths of the process cost together.
class SynthStats : public Object {
	GDCLASS(SynthStats, Object);

protected:
	static void _bind_methods();

public:
	static Dictionary get_totals();
	static void set_load_limit(float p_limit);
	static float get_load_limit();
	// For the tests: what the limit sees right now, the total and the exempt part.
	static Vector2 get_limited_load();
	// For the tests: the control loop of the load limit on a made-up load.
	static PackedInt32Array simulate_load_limit(float p_limit, const PackedFloat32Array &p_load, float p_voice_load, const PackedInt32Array &p_voices, float p_block_seconds);
};

} // namespace godot

#endif // SYNTH_STATS_H
