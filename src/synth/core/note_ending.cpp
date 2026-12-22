#include "note_ending.h"
#include "modulated_parameter.h"
#include "synth_note_context.h"
#include <cmath>

namespace godot {

void NoteEnding::judge(SynthNoteContext *p_context, const ModulatedParameter *p_amplitude, float p_value, float p_sample_rate) {
	// A context that has had no note_on yet is waiting, not over.
	if (ended || p_context->is_note_ready()) {
		return;
	}
	const bool velocity_silent = !(p_context->get_velocity() > 0.0f);
	const bool silent = velocity_silent || std::fabs(p_value) < SILENT_AMPLITUDE;
	const ModulationSource *source = p_amplitude ? p_amplitude->get_mod_source_ptr() : nullptr;

	if (p_context->is_note_off()) {
		const bool resting = !source || source->is_release_finished();
		// Without effects the context ends the note at the release limit
		// whatever is still sounding, so the fade has to be through by then.
		const bool out_of_time = !p_context->get_has_active_tail() &&
				p_context->get_absolute_time() - p_context->get_note_off_time() > SynthNoteContext::RELEASE_LIMIT_SECONDS - 2.0 * FADE_SECONDS;
		// An envelope that is still releasing is played out, also below
		// SILENT_AMPLITUDE: effects with gain would make a step of the rest,
		// and an inverted envelope is silent at note-off and swells afterwards.
		if (velocity_silent || (resting && silent)) {
			finish(p_context);
		} else if ((resting || out_of_time) && fade_length == 0) {
			fade_length = (int)(FADE_SECONDS * p_sample_rate);
			fade_length = fade_length > 0 ? fade_length : 1;
			fade_left = fade_length;
		}
		return;
	}

	if (velocity_silent && p_context->was_started_silent()) {
		finish(p_context);
	} else if (source && source->is_resting_at_zero()) {
		if (!silent) {
			// Something other than the envelope holds the note up (a base value),
			// and whoever turns that down may turn it up again.
			held_audible = true;
		} else if (!held_audible) {
			finish(p_context);
		}
	}
}

void NoteEnding::finish(SynthNoteContext *p_context) {
	ended = true;
	p_context->end_note();
}

} // namespace godot
