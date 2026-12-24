#include "synth_stats.h"
#include "synth_audio_stream_playback.h"
#include <godot_cpp/core/class_db.hpp>

namespace godot {

void SynthStats::_bind_methods() {
	ClassDB::bind_static_method("SynthStats", D_METHOD("get_totals"), &SynthStats::get_totals);
}

Dictionary SynthStats::get_totals() {
	const SynthAudioStreamPlayback::Totals totals = SynthAudioStreamPlayback::get_totals();
	Dictionary result;
	result["dsp_load"] = totals.dsp_load;
	result["dsp_load_peak"] = totals.dsp_load_peak;
	result["voices"] = totals.voices;
	result["playbacks"] = totals.playbacks;
	result["stolen_notes"] = totals.stolen_notes;
	result["late_events"] = totals.late_events;
	result["clipped_samples"] = totals.clipped_samples;
	result["non_finite_samples"] = totals.non_finite_samples;
	result["ramp_overflows"] = totals.ramp_overflows;
	result["pending_events"] = totals.pending_events;
	return result;
}

} // namespace godot
