#ifndef SYNTH_STATS_H
#define SYNTH_STATS_H

#include <godot_cpp/classes/object.hpp>
#include <godot_cpp/variant/dictionary.hpp>

namespace godot {

// What all the synths of the process cost together.
class SynthStats : public Object {
	GDCLASS(SynthStats, Object);

protected:
	static void _bind_methods();

public:
	static Dictionary get_totals();
};

} // namespace godot

#endif // SYNTH_STATS_H
