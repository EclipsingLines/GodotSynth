#include "synth_stats.h"
#include "synth_audio_stream_playback.h"
#include "synth_load_limit.h"
#include <cstdlib>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>
#include <vector>

namespace godot {

void SynthStats::_bind_methods() {
	ClassDB::bind_static_method("SynthStats", D_METHOD("get_totals"), &SynthStats::get_totals);
	ClassDB::bind_static_method("SynthStats", D_METHOD("set_load_limit", "limit"), &SynthStats::set_load_limit);
	ClassDB::bind_static_method("SynthStats", D_METHOD("get_load_limit"), &SynthStats::get_load_limit);
	ClassDB::bind_static_method("SynthStats", D_METHOD("_get_limited_load"), &SynthStats::get_limited_load);
	ClassDB::bind_static_method("SynthStats", D_METHOD("_simulate_load_limit", "limit", "load", "voice_load", "voices", "block_seconds"), &SynthStats::simulate_load_limit);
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
	result["shed_notes"] = totals.shed_notes;
	result["limited_playbacks"] = totals.limited_playbacks;
	return result;
}

void SynthStats::set_load_limit(float p_limit) {
	ERR_FAIL_COND_MSG(!Math::is_finite(p_limit) || p_limit < 0.0f, "SynthStats: load_limit must be 0 (off) or more.");
	SynthLoadLimit::set(p_limit);
}

float SynthStats::get_load_limit() {
	return SynthLoadLimit::get();
}

Vector2 SynthStats::get_limited_load() {
	const SynthLoadLimit::Sum sum = SynthLoadLimit::sum(SynthLoadMeter::now_nsec());
	return Vector2((float)sum.total, (float)sum.exempt);
}

// p_voices: the voices each synth wants to sound, negative for one that sheds
// nothing. p_load: per block, what all of them cost besides p_voice_load for each
// voice. Returns the voices sounding in each block.
PackedInt32Array SynthStats::simulate_load_limit(float p_limit, const PackedFloat32Array &p_load, float p_voice_load, const PackedInt32Array &p_voices, float p_block_seconds) {
	PackedInt32Array result;
	const int count = (int)p_voices.size();
	std::vector<SynthLoadEstimate> estimates(count);
	std::vector<SynthLoadLimiter> limiters(count);
	std::vector<double> loads(count, 0.0);
	for (int i = 0; i < count; i++) {
		limiters[i].reset(synth_load_phase(i));
	}
	for (int block = 0; block < p_load.size(); block++) {
		int all = 0;
		for (int i = 0; i < count; i++) {
			const int wanted = std::abs(p_voices[i]);
			const bool exempt = p_voices[i] < 0;
			const int sounding = MIN(wanted, limiters[i].get_ceiling());
			all += sounding;
			loads[i] = estimates[i].add(p_load[block] / count + p_voice_load * sounding, p_block_seconds, p_limit);
			double total = 0.0;
			double exempted = 0.0;
			for (int j = 0; j < count; j++) {
				total += loads[j];
				exempted += p_voices[j] < 0 ? loads[j] : 0.0;
			}
			limiters[i].update(total, exempted, p_limit, sounding, wanted, exempt, p_block_seconds);
		}
		result.push_back(all);
	}
	return result;
}

} // namespace godot
