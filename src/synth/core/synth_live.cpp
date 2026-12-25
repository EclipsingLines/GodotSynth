#include "synth_live.h"
#include <godot_cpp/classes/engine.hpp>
#include <godot_cpp/classes/engine_debugger.hpp>
#include <godot_cpp/classes/resource_loader.hpp>
#include <godot_cpp/classes/script.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/callable_method_pointer.hpp>

namespace godot {

namespace {
const char *CAPTURE = "godot_synth";
const char *GAME_SCRIPT = "res://addons/godot_synth/live/synth_live_game.gd";
bool attached = false;
} // namespace

void SynthLive::_bind_methods() {
	ClassDB::bind_static_method("SynthLive", D_METHOD("attach"), &SynthLive::attach);
}

void SynthLive::attach() {
#ifdef DEBUG_ENABLED
	if (attached || Engine::get_singleton()->is_editor_hint()) {
		return;
	}
	EngineDebugger *debugger = EngineDebugger::get_singleton();
	if (debugger == nullptr || !debugger->is_active() || debugger->has_capture(CAPTURE)) {
		return;
	}
	debugger->register_message_capture(CAPTURE, callable_mp_static(&SynthLive::on_message));
	attached = true;
#endif
}

void SynthLive::detach() {
#ifdef DEBUG_ENABLED
	EngineDebugger *debugger = EngineDebugger::get_singleton();
	if (attached && debugger != nullptr && debugger->has_capture(CAPTURE)) {
		debugger->unregister_message_capture(CAPTURE);
	}
	attached = false;
#endif
}

bool SynthLive::on_message(const String &p_message, const Array &p_data) {
	ResourceLoader *loader = ResourceLoader::get_singleton();
	if (!loader->exists(GAME_SCRIPT)) {
		return true;
	}
	Ref<Script> script = loader->load(GAME_SCRIPT);
	if (script.is_valid()) {
		script->call("receive", p_message, p_data);
	}
	return true;
}

} // namespace godot
