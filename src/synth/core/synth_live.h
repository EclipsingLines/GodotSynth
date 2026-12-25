#ifndef SYNTH_LIVE_H
#define SYNTH_LIVE_H

#include <godot_cpp/classes/object.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/string.hpp>

namespace godot {

// The game's end of editing while the game runs: takes the editor's messages off
// the debugger link and passes them to live/synth_live_game.gd of the addon. It
// is here so that a game with no script of the addon loaded receives them too.
// Does nothing without a debugger, and in a release build.
class SynthLive : public Object {
	GDCLASS(SynthLive, Object);

	static bool on_message(const String &p_message, const Array &p_data);

protected:
	static void _bind_methods();

public:
	// Main thread. Safe to call any number of times.
	static void attach();
	// At library shutdown.
	static void detach();
};

} // namespace godot

#endif // SYNTH_LIVE_H
