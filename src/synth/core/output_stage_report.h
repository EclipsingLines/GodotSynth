#ifndef OUTPUT_STAGE_REPORT_H
#define OUTPUT_STAGE_REPORT_H

#include "output_stage.h"
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {
namespace OutputStage {

// Main thread only (builds a String). Every call that sends a value to the audio
// thread passes it through here: NaN and inf are refused with a warning and the
// previous value stays.
inline bool reject_non_finite(float p_value, const String &p_what) {
	if (!is_non_finite(p_value)) {
		return false;
	}
	UtilityFunctions::push_warning("GodotSynth: rejected a non-finite value for '" + p_what + "'.");
	return true;
}

} // namespace OutputStage
} // namespace godot

#endif // OUTPUT_STAGE_REPORT_H
